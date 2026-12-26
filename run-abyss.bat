@echo off
rem Runs "The Drowned Vault", the demo of love.graphics3d, in DOSBox inside WSL;
rem WSLg shows the window (and plays the sound) on the Windows desktop.
rem
rem Click into the window to capture the mouse, press Ctrl+F10 to release it.
rem WSLg can't do that, so tools\wslmouse.ps1 takes care of it.
rem
rem Uses bin\love.exe if it exists, otherwise the one built in WSL. The game is
rem copied to ~/lovedos-abyss in WSL, which is also where its save files go.
setlocal
set "DISTRO=Ubuntu-buckrogersdos"

set "S=W=~/lovedos-work; D=~/lovedos-abyss; set -e; mkdir -p $D;"
set "S=%S% EXE=bin/love.exe; [ -f $EXE ] || EXE=$W/repo/bin/love.exe;"
set "S=%S% cp $EXE $D/LOVE.EXE; cp $W/dl/dpmi/bin/CWSDPMI.EXE $D/;"
set "S=%S% rm -rf $D/abyss; cp -r abyss $D/abyss; cd $D;"
set "S=%S% printf '[sdl]\noutput=surface\nautolock=true\n' > dosbox.conf;"
set "S=%S% printf '[dosbox]\nmemsize=16\n[render]\naspect=false\nscaler=normal3x forced\n' >> dosbox.conf;"
set "S=%S% printf '[cpu]\ncputype=486_slow\ncycles=fixed 60000\n[sblaster]\nsbtype=sb16\n' >> dosbox.conf;"
set "S=%S% printf '[autoexec]\nmount c .\nc:\nset BLASTER=A220 I7 D1 H5 T6\nlove abyss\nexit\n' >> dosbox.conf;"
set "S=%S% export SDL_VIDEODRIVER=${SDL_VIDEODRIVER:-x11};"
set "S=%S% exec dosbox -conf dosbox.conf > dosbox.log 2>&1"

start "" /b powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%~dp0tools\wslmouse.ps1" %DISTRO%
wsl.exe -d %DISTRO% --cd "%~dp0." --exec bash -c "%S%"
if errorlevel 1 (
  echo.
  echo The demo could not be started. Is the WSL distro "%DISTRO%" installed,
  echo with DOSBox and ~/lovedos-work? See ~/lovedos-abyss/dosbox.log in WSL.
  pause
)
