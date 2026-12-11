@echo off
setlocal
cd /d "%~dp0"
echo.
echo   Breyta Shell installer
echo   ---------------------
echo.
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%~dp0install.ps1" -RestartExplorer %*
set "CODE=%ERRORLEVEL%"
echo.
if not "%CODE%"=="0" (
    echo Installation failed with exit code %CODE%.
    echo Read README.txt, or run install.ps1 without -RestartExplorer to see the error.
) else (
    echo Installation complete. Right-click a .doc or .docx file and choose "Convert to PDF".
)
echo.
pause
exit /b %CODE%
