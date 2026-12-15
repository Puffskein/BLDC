@echo off
setlocal
cd /d "%~dp0"
where iverilog.exe >nul 2>&1
if errorlevel 1 set "PATH=C:\iverilog\bin;%PATH%"
python -B -X utf8 run.py --browse
if errorlevel 1 (
  echo Simulation stopped. Check the first error above.
  pause
  exit /b 1
)
