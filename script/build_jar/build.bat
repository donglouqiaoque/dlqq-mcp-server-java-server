@echo off
setlocal EnableExtensions

REM ============================================================
REM dlqq-mcp-server - build and copy artifacts to .runtime
REM
REM Fixed location: <project root>\script\build_jar\build.bat
REM Project root is two levels above this script folder.
REM
REM Usage:
REM   build.bat [-ai]
REM
REM   -ai (ai, --ai and /ai are also accepted) selects AI/automation mode:
REM       skip the final pause and keep existing .runtime\libs jars,
REM       so the MCP server may keep running while the JAR is replaced.
REM   Without -ai the script pauses at the end and performs a clean build
REM   (old jars are removed first).
REM
REM Output:
REM   .runtime\dlqq_mcp_server.jar   (thin jar)
REM   .runtime\libs\*.jar            (runtime dependencies)
REM   .runtime\THIRD-PARTY-NOTICES.txt (copied from project root)
REM
REM Toolchain (self-contained runtime under .runtime):
REM   Java  : .runtime\java          (bundled JDK)
REM   Maven : .runtime\maven         (bundled Maven)
REM
REM .env\bin is a read-only sample used ONLY to create .runtime. It is never
REM modified and never used after .runtime exists. When .runtime is missing the
REM toolchain this script bootstraps it from .env\bin automatically.
REM
REM RULE: this file must stay ASCII-only. Do NOT add CJK characters
REM       to a .bat file (cmd codepage would garble them).
REM ============================================================

REM This script lives in <project root>\script\build_jar\
set "SCRIPT_DIR=%~dp0"
if "%SCRIPT_DIR:~-1%"=="\" set "SCRIPT_DIR=%SCRIPT_DIR:~0,-1%"
for %%I in ("%SCRIPT_DIR%\..\..") do set "PROJECT_DIR=%%~fI"
set "ENV_DIR=%PROJECT_DIR%\.env"
set "ENV_BIN=%ENV_DIR%\bin"
set "RUNTIME_DIR=%PROJECT_DIR%\.runtime"
set "TARGET_DIR=%PROJECT_DIR%\target"

echo [INFO] Project dir: "%PROJECT_DIR%"
echo [INFO] Runtime dir: "%RUNTIME_DIR%"
echo.

cd /d "%PROJECT_DIR%"

set "AI_MODE=0"
set "NOPAUSE=0"
set "HOT_BUILD=0"
:parse
if "%~1"=="" goto parsed
if /i "%~1"=="ai"   ( set "AI_MODE=1" & shift & goto parse )
if /i "%~1"=="-ai"  ( set "AI_MODE=1" & shift & goto parse )
if /i "%~1"=="--ai" ( set "AI_MODE=1" & shift & goto parse )
if /i "%~1"=="/ai"  ( set "AI_MODE=1" & shift & goto parse )
echo [WARN] Unknown argument ignored: %~1
shift & goto parse
:parsed

REM AI mode: MCP tool calls pass -ai; skip pause and keep the loaded jars.
if "%AI_MODE%"=="1" (
    set "NOPAUSE=1"
    set "HOT_BUILD=1"
)

if "%HOT_BUILD%"=="1" (
    echo [INFO] Library mode: keep existing jars
) else (
    echo [INFO] Library mode: clean - delete old jars first
)
echo.

set "JAR_NAME=dlqq_mcp_server.jar"

REM The toolchain lives inside .runtime so the whole folder stays self-contained.
REM When it is missing (fresh checkout, or after cleaning .runtime) bootstrap it
REM once from the read-only sample in .env\bin. .env is never used afterwards.
set "JAVA_HOME=%RUNTIME_DIR%\java"
set "MVN=%RUNTIME_DIR%\maven\bin\mvn.cmd"

if not exist "%JAVA_HOME%\bin\java.exe" (
    call :bootstrap_toolchain "java"
    if errorlevel 1 exit /b 1
)
if not exist "%MVN%" (
    call :bootstrap_toolchain "maven"
    if errorlevel 1 exit /b 1
)

if not exist "%JAVA_HOME%\bin\java.exe" (
    echo [ERROR] Java not found: "%JAVA_HOME%\bin\java.exe"
    echo [ERROR] Expected the bundled JDK under: "%RUNTIME_DIR%\java"
    echo [ERROR] Bootstrap source: "%ENV_BIN%\java"
    call :do_pause
    exit /b 1
)
if not exist "%MVN%" (
    echo [ERROR] Maven not found: "%MVN%"
    echo [ERROR] Expected the bundled Maven under: "%RUNTIME_DIR%\maven"
    echo [ERROR] Bootstrap source: "%ENV_BIN%\maven"
    call :do_pause
    exit /b 1
)

echo [INFO] JAVA_HOME: "%JAVA_HOME%"
echo [INFO] MVN      : "%MVN%"
echo.

echo [INFO] Maven version:
call "%MVN%" -v
echo.

echo [INFO] Java version:
"%JAVA_HOME%\bin\java.exe" -version 2>&1
echo.

echo [INFO] ========================================
echo [INFO] Building Java project...
echo [INFO] ========================================
echo.

call "%MVN%" clean package -DskipTests

if %ERRORLEVEL% neq 0 (
    echo [ERROR] Maven build failed!
    call :do_pause
    exit /b 1
)

echo.
echo [INFO] Maven build success!
echo [INFO] Copying artifacts to "%RUNTIME_DIR%" ...

if not exist "%RUNTIME_DIR%\libs" mkdir "%RUNTIME_DIR%\libs"

REM Clean mode (default): delete old jars before copying. The running server
REM holds loaded jars open, so a clean build requires the server to be stopped.
REM hot-build skips this deletion and lets robocopy overwrite changed jars.
if "%HOT_BUILD%"=="0" (
    echo [INFO] Removing old jars from "%RUNTIME_DIR%\libs" ...
    del /q "%RUNTIME_DIR%\libs\*.jar" >nul 2>&1
    if exist "%RUNTIME_DIR%\libs\*.jar" (
        echo [WARN] Some old jars are still locked and were not deleted.
        echo [WARN] Stop the running server, or use: build.bat -ai
    )
)

copy /Y "%TARGET_DIR%\%JAR_NAME%" "%RUNTIME_DIR%\%JAR_NAME%" >nul
if %ERRORLEVEL% neq 0 (
    echo [ERROR] Failed to copy %JAR_NAME%
    echo [ERROR] Source: "%TARGET_DIR%\%JAR_NAME%"
    echo [ERROR] Target: "%RUNTIME_DIR%\%JAR_NAME%"
    echo [ERROR] Hint: stop the running server or use -ai, then retry.
    call :do_pause
    exit /b 1
)

REM Copy the version declaration file next to the jar: the release layout only
REM has .runtime (the jar folder); runtime code has no parent-directory fallback.
if exist "%PROJECT_DIR%\THIRD-PARTY-NOTICES.txt" (
    copy /Y "%PROJECT_DIR%\THIRD-PARTY-NOTICES.txt" "%RUNTIME_DIR%\THIRD-PARTY-NOTICES.txt" >nul
    if errorlevel 1 (
        echo [ERROR] Failed to copy THIRD-PARTY-NOTICES.txt to "%RUNTIME_DIR%"
        call :do_pause
        exit /b 1
    )
    echo [INFO] Notices: "%RUNTIME_DIR%\THIRD-PARTY-NOTICES.txt"
) else (
    echo [WARN] THIRD-PARTY-NOTICES.txt not found: "%PROJECT_DIR%\THIRD-PARTY-NOTICES.txt"
)

if not exist "%TARGET_DIR%\libs" (
    echo [ERROR] "%TARGET_DIR%\libs" not found.
    echo [ERROR] Check the maven-dependency-plugin configuration.
    call :do_pause
    exit /b 1
)

robocopy "%TARGET_DIR%\libs" "%RUNTIME_DIR%\libs" *.jar /NJH /NJS /NDL /NP /R:1 /W:1 >nul
if %ERRORLEVEL% GEQ 8 (
    echo [ERROR] Failed to copy dependency jars to "%RUNTIME_DIR%\libs"
    echo [ERROR] Hint: stop the running server or use -ai, then retry.
    call :do_pause
    exit /b 1
)

echo.
echo [INFO] ========================================
echo [INFO] Build completed
echo [INFO] ========================================
echo [INFO] JAR : "%RUNTIME_DIR%\%JAR_NAME%"
echo [INFO] Libs: "%RUNTIME_DIR%\libs"
echo.
call :do_pause

endlocal
exit /b 0

:do_pause
if "%NOPAUSE%"=="0" pause
exit /b 0

REM ------------------------------------------------------------
REM bootstrap_toolchain <name>
REM   Copies <name> from the read-only sample .env\bin into .runtime
REM   when the runtime copy is missing. .env is only a template and is
REM   never modified.
REM   Returns 0 on success, 1 when the sample is absent or the copy fails.
REM ------------------------------------------------------------
:bootstrap_toolchain
setlocal EnableExtensions
set "TOOL=%~1"
set "SRC=%ENV_BIN%\%TOOL%"
set "DST=%RUNTIME_DIR%\%TOOL%"

if not exist "%SRC%\" (
    echo [ERROR] "%TOOL%" is missing from .runtime and the sample is absent.
    echo [ERROR] Expected the read-only sample at: "%SRC%"
    echo [ERROR] Restore .env\bin\%TOOL% (or .env\zip) and retry.
    endlocal & exit /b 1
)

echo [INFO] Bootstrapping "%TOOL%" from .env: "%SRC%" -> "%DST%"
if not exist "%DST%\" mkdir "%DST%" >nul 2>&1
robocopy "%SRC%" "%DST%" /E /NFL /NDL /NJH /NJS /NP /R:1 /W:1 >nul
if errorlevel 8 (
    echo [ERROR] Failed to copy "%TOOL%" into .runtime.
    endlocal & exit /b 1
)
echo [INFO] Bootstrapped "%TOOL%".
endlocal & exit /b 0
