[CmdletBinding(PositionalBinding = $false)]
param(
    [string]$ExePath = "",
    [string]$PidOutFile = "",
    [string]$LaunchNonce = "",
    [Parameter(ValueFromRemainingArguments = $true)]
    [string[]]$AppArgs
)

$defaultZpExe = Join-Path (Join-Path $env:ProgramFiles "ZingPlay") "launcher.exe"
$exePath = if (-not [string]::IsNullOrWhiteSpace($ExePath)) { $ExePath } else { $defaultZpExe }
$workDir = Split-Path -Parent $exePath

if (-not (Test-Path -LiteralPath $exePath -PathType Leaf)) {
    exit 1
}

try {
    $exeItem = Get-Item -LiteralPath $exePath -Force -ErrorAction Stop
    if ($exeItem.Attributes -band [System.IO.FileAttributes]::ReparsePoint) {
        exit 2
    }
    $dirItem = Get-Item -LiteralPath $workDir -Force -ErrorAction Stop
    if ($dirItem.Attributes -band [System.IO.FileAttributes]::ReparsePoint) {
        exit 2
    }
} catch {
    exit 2
}

Add-Type -TypeDefinition @"
using System;
using System.Runtime.InteropServices;
using System.Text;

public static class ZingPlaySaferLauncher {
    [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
    public struct STARTUPINFO {
        public int cb;
        public string lpReserved;
        public string lpDesktop;
        public string lpTitle;
        public int dwX, dwY, dwXSize, dwYSize, dwXCountChars, dwYCountChars, dwFillAttribute, dwFlags;
        public short wShowWindow, cbReserved2;
        public IntPtr lpReserved2, hStdInput, hStdOutput, hStdError;
    }

    [StructLayout(LayoutKind.Sequential)]
    public struct PROCESS_INFORMATION {
        public IntPtr hProcess, hThread;
        public int dwProcessId, dwThreadId;
    }

    [StructLayout(LayoutKind.Sequential)]
    public struct FILETIME {
        public uint dwLowDateTime;
        public uint dwHighDateTime;
    }

    [DllImport("advapi32.dll", SetLastError = true)]
    private static extern bool SaferCreateLevel(uint dwScopeId, uint dwLevelId, uint OpenFlags, out IntPtr pLevelHandle, IntPtr lpReserved);

    [DllImport("advapi32.dll", SetLastError = true)]
    private static extern bool SaferComputeTokenFromLevel(IntPtr LevelHandle, IntPtr InAccessToken, out IntPtr OutAccessToken, uint dwFlags, IntPtr lpReserved);

    [DllImport("advapi32.dll", SetLastError = true)]
    private static extern bool SaferCloseLevel(IntPtr hLevelHandle);

    [DllImport("advapi32.dll", SetLastError = true, CharSet = CharSet.Unicode)]
    private static extern bool CreateProcessAsUserW(
        IntPtr hToken,
        string lpApplicationName,
        string lpCommandLine,
        IntPtr lpProcessAttributes,
        IntPtr lpThreadAttributes,
        bool bInheritHandles,
        uint dwCreationFlags,
        IntPtr lpEnvironment,
        string lpCurrentDirectory,
        ref STARTUPINFO lpStartupInfo,
        out PROCESS_INFORMATION lpProcessInformation
    );

    [DllImport("kernel32.dll", SetLastError = true)]
    private static extern bool GetProcessTimes(
        IntPtr hProcess,
        out FILETIME lpCreationTime,
        out FILETIME lpExitTime,
        out FILETIME lpKernelTime,
        out FILETIME lpUserTime
    );

    [DllImport("kernel32.dll", SetLastError = true, CharSet = CharSet.Unicode)]
    private static extern bool QueryFullProcessImageNameW(
        IntPtr hProcess,
        uint dwFlags,
        StringBuilder lpExeName,
        ref uint lpdwSize
    );

    [DllImport("kernel32.dll")]
    private static extern bool FreeConsole();

    [DllImport("kernel32.dll")]
    private static extern bool CloseHandle(IntPtr hObject);

    public static int LaunchNormalUser(
        string exePath,
        string cmdLine,
        string workDir,
        out int outPid,
        out ulong outCreationFiletime,
        out string outCanonicalExe
    ) {
        const uint SAFER_SCOPEID_USER = 2;
        const uint SAFER_LEVELID_NORMALUSER = 0x20000;
        const uint SAFER_LEVEL_OPEN = 1;
        const uint CREATE_NEW_PROCESS_GROUP = 0x00000200;

        outPid = 0;
        outCreationFiletime = 0;
        outCanonicalExe = exePath;

        IntPtr hLevel = IntPtr.Zero;
        IntPtr hToken = IntPtr.Zero;

        try {
            if (!SaferCreateLevel(SAFER_SCOPEID_USER, SAFER_LEVELID_NORMALUSER, SAFER_LEVEL_OPEN, out hLevel, IntPtr.Zero)) {
                return Marshal.GetLastWin32Error();
            }
            if (!SaferComputeTokenFromLevel(hLevel, IntPtr.Zero, out hToken, 0, IntPtr.Zero)) {
                return Marshal.GetLastWin32Error();
            }

            // Detach hidden console so Flutter does not bind launcher to a closing console.
            FreeConsole();

            STARTUPINFO si = new STARTUPINFO();
            si.cb = Marshal.SizeOf(si);
            si.lpDesktop = "winsta0\\default";

            PROCESS_INFORMATION pi;
            if (!CreateProcessAsUserW(hToken, exePath, cmdLine, IntPtr.Zero, IntPtr.Zero, false, CREATE_NEW_PROCESS_GROUP, IntPtr.Zero, workDir, ref si, out pi)) {
                return Marshal.GetLastWin32Error();
            }

            try {
                outPid = pi.dwProcessId;
                FILETIME cFt, eFt, kFt, uFt;
                if (GetProcessTimes(pi.hProcess, out cFt, out eFt, out kFt, out uFt)) {
                    outCreationFiletime = (((ulong)cFt.dwHighDateTime) << 32) | (ulong)cFt.dwLowDateTime;
                }
                StringBuilder sb = new StringBuilder(1024);
                uint sz = (uint)sb.Capacity;
                if (QueryFullProcessImageNameW(pi.hProcess, 0, sb, ref sz) && sz > 0) {
                    outCanonicalExe = sb.ToString();
                }
            }
            finally {
                CloseHandle(pi.hProcess);
                CloseHandle(pi.hThread);
            }
            return 0;
        }
        finally {
            if (hToken != IntPtr.Zero) CloseHandle(hToken);
            if (hLevel != IntPtr.Zero) SaferCloseLevel(hLevel);
        }
    }
}
"@

$quotedArgs = ""
if ($AppArgs -and $AppArgs.Count -gt 0) {
    $escaped = $AppArgs | ForEach-Object { '"' + ($_ -replace '"', '\"') + '"' }
    $quotedArgs = " " + ($escaped -join " ")
}
$cmdLine = '"' + $exePath + '"' + $quotedArgs

[int]$launchedPid = 0
[uint64]$launchedCreationFt = 0
[string]$launchedExe = ""

$err = [ZingPlaySaferLauncher]::LaunchNormalUser(
    $exePath,
    $cmdLine,
    $workDir,
    [ref]$launchedPid,
    [ref]$launchedCreationFt,
    [ref]$launchedExe
)

if ($err -eq 0 -and -not [string]::IsNullOrWhiteSpace($PidOutFile)) {
    try {
        $outParent = Split-Path -Parent $PidOutFile
        if (-not [string]::IsNullOrWhiteSpace($outParent) -and (Test-Path -LiteralPath $outParent)) {
            $parentItem = Get-Item -LiteralPath $outParent -Force -ErrorAction Stop
            if ($parentItem.Attributes -band [System.IO.FileAttributes]::ReparsePoint) {
                exit 3
            }
        }
        if (Test-Path -LiteralPath $PidOutFile) {
            $dstItem = Get-Item -LiteralPath $PidOutFile -Force -ErrorAction Stop
            if ($dstItem.Attributes -band [System.IO.FileAttributes]::ReparsePoint) {
                exit 3
            }
        }
        $payloadObj = [ordered]@{
            pid               = [int]$launchedPid
            creation_filetime = [uint64]$launchedCreationFt
            canonical_exe     = [string]$launchedExe
            nonce             = [string]$LaunchNonce
            ts                = [double][DateTimeOffset]::UtcNow.ToUnixTimeMilliseconds() / 1000.0
        }
        $jsonText = $payloadObj | ConvertTo-Json -Compress
        $tmpOut = "$PidOutFile.$PID.tmp"
        $utf8NoBom = New-Object System.Text.UTF8Encoding($false)
        [System.IO.File]::WriteAllText($tmpOut, $jsonText, $utf8NoBom)
        if (Test-Path -LiteralPath $PidOutFile) {
            $dstItem2 = Get-Item -LiteralPath $PidOutFile -Force -ErrorAction Stop
            if ($dstItem2.Attributes -band [System.IO.FileAttributes]::ReparsePoint) {
                Remove-Item -LiteralPath $tmpOut -Force -ErrorAction SilentlyContinue
                exit 3
            }
        }
        Move-Item -LiteralPath $tmpOut -Destination $PidOutFile -Force
    } catch {
        exit 4
    }
}

exit $err
