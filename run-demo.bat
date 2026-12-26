@echo off
rem Runs the LoveDOS demo in DOSBox inside WSL; WSLg shows the window (and
rem plays the sound) on the Windows desktop.
rem
rem Uses bin\love.exe if it exists, otherwise the one built in WSL. The game is
rem copied to ~/lovedos-demo in WSL, which is also where its save files go.
setlocal
set "DISTRO=Ubuntu-buckrogersdos"

set "S=W=~/lovedos-work; D=~/lovedos-demo; set -e; mkdir -p $D;"
set "S=%S% EXE=bin/love.exe; [ -f $EXE ] || EXE=$W/repo/bin/love.exe;"
set "S=%S% cp $EXE $D/LOVE.EXE; cp $W/dl/dpmi/bin/CWSDPMI.EXE $D/;"
set "S=%S% rm -rf $D/demo; cp -r demo $D/demo; cd $D;"
set "S=%S% printf '[sdl]\noutput=surface\nautolock=false\n' > dosbox.conf;"
set "S=%S% printf '[dosbox]\nmemsize=16\n[render]\naspect=false\nscaler=normal3x forced\n' >> dosbox.conf;"
set "S=%S% printf '[cpu]\ncputype=486_slow\ncycles=fixed 60000\n[sblaster]\nsbtype=sb16\n' >> dosbox.conf;"
set "S=%S% printf '[autoexec]\nmount c .\nc:\nset BLASTER=A220 I7 D1 H5 T6\nlove demo\nexit\n' >> dosbox.conf;"
set "S=%S% exec dosbox -conf dosbox.conf > dosbox.log 2>&1"

wsl.exe -d %DISTRO% --cd "%~dp0." --exec bash -c "%S%"
if errorlevel 1 (
  echo.
  echo The demo could not be started. Is the WSL distro "%DISTRO%" installed,
  echo with DOSBox and ~/lovedos-work? See ~/lovedos-demo/dosbox.log in WSL.
  pause
)
