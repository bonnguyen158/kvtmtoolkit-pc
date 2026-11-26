[CmdletBinding(PositionalBinding = $false)]
param(
    [string]$ExePath = "",
    [Parameter(ValueFromRemainingArguments = $true)]
    [string[]]$AppArgs
)

$exePath = if (-not [string]::IsNullOrWhiteSpace($ExePath)) { $ExePath } else { "C:\Program Files\ZingPlay\launcher.exe" }
$workDir = Split-Path -Parent $exePath

if (-not (Test-Path -LiteralPath $exePath)) {
    Add-Type -AssemblyName System.Windows.Forms
    [System.Windows.Forms.MessageBox]::Show("Không tìm thấy file: $exePath", "ZingPlay Launcher", 0, 16) | Out-Null
    exit 1
}

# Self-heal if a ZingPlay auto-update triggered the explorer.exe loop or reset shortcuts
$factoryExplorers = @(Get-CimInstance Win32_Process -Filter "Name='explorer.exe'" -ErrorAction SilentlyContinue | Where-Object {
    $_.CommandLine -match '/factory,\{75dff2b7-6936-4c06-a8bb-676a7b00b24b\}' -or $_.CommandLine -match 'ZingPlay\\launcher\.exe'
})
if ($factoryExplorers.Count -gt 3) {
    for ($k = 0; $k -lt 4; $k++) {
        Get-Process -Name "launcher" -ErrorAction SilentlyContinue | Where-Object { $_.Path -eq $exePath } | Stop-Process -Force -ErrorAction SilentlyContinue
        Get-CimInstance Win32_Process -Filter "Name='explorer.exe'" -ErrorAction SilentlyContinue | Where-Object {
            $_.CommandLine -match '/factory,\{75dff2b7-6936-4c06-a8bb-676a7b00b24b\}' -or $_.CommandLine -match 'ZingPlay\\launcher\.exe'
        } | ForEach-Object { Stop-Process -Id $_.ProcessId -Force -ErrorAction SilentlyContinue }
        Start-Sleep -Milliseconds 200
    }
}

$wsh = New-Object -ComObject WScript.Shell
$vbsPath = Join-Path $PSScriptRoot "Launch-ZingPlay.vbs"
foreach ($lnkFile in @("C:\Users\Public\Desktop\ZingPlay.lnk", "C:\ProgramData\Microsoft\Windows\Start Menu\Programs\ZingPlay.lnk")) {
    if (Test-Path $lnkFile) {
        $sc = $wsh.CreateShortcut($lnkFile)
        if ($sc.TargetPath -notmatch 'wscript\.exe$') {
            $sc.TargetPath = "C:\Windows\System32\wscript.exe"
            $sc.Arguments = "`"$vbsPath`""
            $sc.WorkingDirectory = $workDir
            $sc.IconLocation = "$exePath,0"
            $sc.Save()
        }
    }
}

Add-Type -TypeDefinition @"
using System;
using System.Runtime.InteropServices;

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
    public struct SID_AND_ATTRIBUTES {
        public IntPtr Sid;
        public uint Attributes;
    }

    [StructLayout(LayoutKind.Sequential)]
    public struct TOKEN_MANDATORY_LABEL {
        public SID_AND_ATTRIBUTES Label;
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

    [DllImport("kernel32.dll")]
    private static extern bool FreeConsole();

    [DllImport("kernel32.dll")]
    private static extern bool CloseHandle(IntPtr hObject);

    public static int LaunchNormalUser(string exePath, string cmdLine, string workDir) {
        const uint SAFER_SCOPEID_USER = 2;
        const uint SAFER_LEVELID_NORMALUSER = 0x20000;
        const uint SAFER_LEVEL_OPEN = 1;
        const uint CREATE_NEW_PROCESS_GROUP = 0x00000200;

        IntPtr hLevel = IntPtr.Zero;
        IntPtr hToken = IntPtr.Zero;

        try {
            if (!SaferCreateLevel(SAFER_SCOPEID_USER, SAFER_LEVELID_NORMALUSER, SAFER_LEVEL_OPEN, out hLevel, IntPtr.Zero)) {
                return Marshal.GetLastWin32Error();
            }
            if (!SaferComputeTokenFromLevel(hLevel, IntPtr.Zero, out hToken, 0, IntPtr.Zero)) {
                return Marshal.GetLastWin32Error();
            }

            // Detach PowerShell's hidden console so Flutter's AttachConsole(ATTACH_PARENT_PROCESS)
            // does not bind launcher.exe to a console that closes when this script exits.
            FreeConsole();

            STARTUPINFO si = new STARTUPINFO();
            si.cb = Marshal.SizeOf(si);
            si.lpDesktop = "winsta0\\default";

            PROCESS_INFORMATION pi;
            if (!CreateProcessAsUserW(hToken, exePath, cmdLine, IntPtr.Zero, IntPtr.Zero, false, CREATE_NEW_PROCESS_GROUP, IntPtr.Zero, workDir, ref si, out pi)) {
                return Marshal.GetLastWin32Error();
            }

            CloseHandle(pi.hProcess);
            CloseHandle(pi.hThread);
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

$err = [ZingPlaySaferLauncher]::LaunchNormalUser($exePath, $cmdLine, $workDir)

# Ensure zingplaypc:// deep-link login callbacks also go through the token-lowering wrapper
if ($err -eq 0 -and (-not $AppArgs -or $AppArgs.Count -eq 0)) {
    $vbsWrapper = "`"C:\Windows\System32\wscript.exe`" `"$vbsPath`" `"%1`""
    for ($i = 0; $i -lt 8; $i++) {
        Start-Sleep -Milliseconds 500
        $regCmdPath = "HKCU:\Software\Classes\zingplaypc\shell\open\command"
        if (Test-Path $regCmdPath) {
            $curVal = (Get-ItemProperty -Path $regCmdPath -ErrorAction SilentlyContinue).'(default)'
            if ($curVal -and $curVal -ne $vbsWrapper) {
                Set-ItemProperty -Path $regCmdPath -Name "(default)" -Value $vbsWrapper -ErrorAction SilentlyContinue
            }
        }
    }
}

exit $err
