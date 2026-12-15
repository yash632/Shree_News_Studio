@echo off
title Shree News Studio - Local Server (Laptop + Mobile)
echo ===================================================
echo    SHREE NEWS STUDIO - INSTANT LOCAL RUNNER
echo ===================================================
echo.
echo [1] Laptop URL : http://localhost:5000
for /f "tokens=2 delims=:" %%a in ('ipconfig ^| findstr /c:"IPv4 Address"') do (
    for /f "tokens=* delims= " %%b in ("%%a") do (
        echo [2] Mobile URL : http://%%b:5000  (Same Wi-Fi par phone me kholen)
    )
)
echo.
start http://localhost:5000
python app.py
pause
