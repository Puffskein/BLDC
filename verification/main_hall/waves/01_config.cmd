@echo off
cd /d "%~dp0"
where gtkwave.exe >nul 2>&1
if errorlevel 1 set "PATH=C:\iverilog\bin;%PATH%"
gtkwave.exe "config.vcd" "01_config.gtkw"
if errorlevel 1 pause
