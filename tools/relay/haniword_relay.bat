@echo off
rem HaniWord relay: send keys typed in this window to the HaniWord keyboard on the iPad
cd /d "%~dp0"
py -3 "%~dp0haniword_relay.py"
if errorlevel 1 pause
