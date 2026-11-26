@echo off
title KVTM Toolkit PC
cd /d "%~dp0"
echo ============================================================
echo   KVTM TOOLKIT PC - LAUNCHING
echo ============================================================
python gui.py
if %ERRORLEVEL% NEQ 0 (
    echo [!] Failed to start gui.py. ErrorLevel=%ERRORLEVEL%
    pause
)
