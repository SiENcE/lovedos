@echo off
rem Runs the demo with LOVE 11.5 on Windows; run-demo.bat uses DOSBox instead.
rem Options are passed on to the demo.
call "%~dp0love11\run.bat" demo %*
