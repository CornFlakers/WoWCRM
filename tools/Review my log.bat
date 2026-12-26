@echo off
rem Compares your uploaded log with good players of your spec. Needs your own free Warcraft Logs key.
cd /d "%~dp0.."
python tools\review_log.py --open
pause
