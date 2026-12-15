@echo off
setlocal
title Shree News Mobile App - Direct Local Run (No GitHub Actions)
set "PATH=%LOCALAPPDATA%\flutter\bin;%LOCALAPPDATA%\Android\Sdk\platform-tools;%PATH%"
for /d %%D in ("C:\Program Files\Eclipse Adoptium\jdk-17*") do (
    set "JAVA_HOME=%%D"
    set "PATH=%%D\bin;%PATH%"
)
if not defined ANDROID_HOME set "ANDROID_HOME=%LOCALAPPDATA%\Android\Sdk"
echo =====================================================================
echo   SHREE NEWS MOBILE APP - DIRECT USB/WIFI RUN (NO 30-MIN WAIT)
echo =====================================================================
echo.

where flutter >nul 2>nul
if %errorlevel% neq 0 (
    echo [!] Flutter SDK install nahi hai.
    echo     Run: winget install --id=Google.Flutter -e
    pause
    exit /b 1
)


where java >nul 2>nul
if %errorlevel% neq 0 (
    echo [!] Java 17 JDK install nahi hai.
    echo     Run: winget install --id=EclipseAdoptium.Temurin.17.JDK -e
    pause
    exit /b 1
)

echo [*] Syncing mobile_app into clean_local...
if not exist "%~dp0clean_local" (
    call flutter create -t app --org com.shreenews --project-name studio "%~dp0clean_local"
)

if exist "%~dp0clean_local\lib" rmdir /s /q "%~dp0clean_local\lib"
mkdir "%~dp0clean_local\lib"
xcopy /E /Y /I "%~dp0lib\*" "%~dp0clean_local\lib\" >nul
xcopy /E /Y /I "%~dp0assets\*" "%~dp0clean_local\assets\" >nul
copy /Y "%~dp0pubspec.yaml" "%~dp0clean_local\pubspec.yaml" >nul

if exist "%~dp0android\app\src\main\AndroidManifest.xml" (
    copy /Y "%~dp0android\app\src\main\AndroidManifest.xml" "%~dp0clean_local\android\app\src\main\AndroidManifest.xml" >nul
)
if exist "%~dp0android\app\src\main\kotlin" (
    if exist "%~dp0clean_local\android\app\src\main\kotlin" rmdir /s /q "%~dp0clean_local\android\app\src\main\kotlin"
    mkdir "%~dp0clean_local\android\app\src\main\kotlin"
    xcopy /E /Y /I "%~dp0android\app\src\main\kotlin\*" "%~dp0clean_local\android\app\src\main\kotlin\" >nul
)
if exist "%~dp0clean_local\android\app\src\main\res\mipmap-anydpi-v26" rmdir /s /q "%~dp0clean_local\android\app\src\main\res\mipmap-anydpi-v26"
if exist "%~dp0android\app\src\main\res" (
    xcopy /E /Y /I "%~dp0android\app\src\main\res\*" "%~dp0clean_local\android\app\src\main\res\" >nul
)
if exist "%~dp0clean_local\android\build.gradle.kts" del /q "%~dp0clean_local\android\build.gradle.kts"
if exist "%~dp0clean_local\android\app\build.gradle.kts" del /q "%~dp0clean_local\android\app\build.gradle.kts"
if exist "%~dp0android\build.gradle" copy /Y "%~dp0android\build.gradle" "%~dp0clean_local\android\build.gradle" >nul
if exist "%~dp0android\app\build.gradle" copy /Y "%~dp0android\app\build.gradle" "%~dp0clean_local\android\app\build.gradle" >nul
if exist "%~dp0android\app\release.jks" copy /Y "%~dp0android\app\release.jks" "%~dp0clean_local\android\app\release.jks" >nul

findstr /c:"flutter.minSdkVersion=24" "%~dp0clean_local\android\local.properties" >nul 2>nul
if %errorlevel% neq 0 (
    echo.>>"%~dp0clean_local\android\local.properties"
    echo flutter.minSdkVersion=24>>"%~dp0clean_local\android\local.properties"
    echo flutter.compileSdkVersion=34>>"%~dp0clean_local\android\local.properties"
    echo flutter.targetSdkVersion=34>>"%~dp0clean_local\android\local.properties"
)

cd /d "%~dp0clean_local"
call flutter pub get

echo.
echo [*] Available Devices:
call flutter devices
echo.
echo [*] Phone USB (USB Debugging ON) ya Wireless Debugging se connect hona chahiye.
echo [*] Running directly on phone (Hot Reload ke liye terminal me 'r' dabayein)...
call flutter run
pause
