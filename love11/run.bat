@echo off
rem Runs a game made for LoveDOS with LOVE 11 on Windows, eg. `run demo` or
rem `run abyss --tour`. A game's directory can also be dropped on this file.
setlocal
set "LOVE=%ProgramFiles%\LOVE\love.exe"
if not exist "%LOVE%" for /d %%d in ("%ProgramFiles%\love-11*") do set "LOVE=%%d\love.exe"
for %%i in (love.exe) do if not "%%~$PATH:i"=="" set "LOVE=%%~$PATH:i"
if not exist "%LOVE%" (
  echo LOVE 11.5 was not found. It can be downloaded from https://love2d.org
  pause
  exit /b 1
)
set "GAME=%~1"
if "%GAME%"=="" set "GAME=demo"
cd /d "%~dp0.."
start "" "%LOVE%" "%~dp0." "%GAME%" %2 %3 %4 %5 %6 %7 %8 %9
