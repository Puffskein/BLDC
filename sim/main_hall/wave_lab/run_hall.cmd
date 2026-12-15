@echo off
setlocal
cd /d "%~dp0"
where iverilog.exe >nul 2>&1
if errorlevel 1 set "PATH=C:\iverilog\bin;%PATH%"
set "GAP=100"
set "FILTER=4"
python -B -X utf8 run.py --case hall --gap %GAP% --filter %FILTER% --browse
if errorlevel 1 (
  echo Simulation stopped. Check the first error above.
  pause
  exit /b 1
)
