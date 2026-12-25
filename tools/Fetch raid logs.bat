@echo off
rem Optional: counts what players use, with your own free Warcraft Logs key (/crm logs in the game).
cd /d "%~dp0"
python update_data.py --logs
pause
