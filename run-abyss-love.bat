@echo off
rem Runs "The Drowned Vault" with LOVE 11.5 on Windows; run-abyss.bat uses DOSBox
rem instead. Options are passed on, eg. `run-abyss-love --tour`.
call "%~dp0love11\run.bat" abyss %*
