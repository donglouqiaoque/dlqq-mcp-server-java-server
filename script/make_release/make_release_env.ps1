# ============================================================
# make_release_env.ps1 - build the shippable release package
#
# .runtime is the full working environment.
# .release only carries what an end user needs, plus every license file.
#
# Layout produced:
#   .release\dmsjs-<version>\
#       bin\    the payload that goes into the archive
#       zip\    dmsjs-<version>-win-x86_64-bin.tar.xz
#       exe\    dmsjs-<version>-win-x86_64-installer.exe
#   .release\.iss_files\
#       dmsjs-<version>-installer.iss   generated script fed to ISCC (step 13)
#
# Steps:
#   0. build the launcher, then the project             -> .runtime\start-http.exe,
#      compile_start\compile_start_exe.bat -ai             .runtime\dlqq_mcp_server.jar
#      build_jar\build.bat -ai
#   1. read <revision> from pom.xml
#   2. rename any existing bin / zip / exe to *.old-<stamp>
#   3. create fresh bin / zip / exe
#   4. jlink a minimal JRE from .runtime\java\jmods      -> bin\java
#   5. copy the Java license material                    -> bin\java\legal (+ LICENSE)
#   6. copy the minimal Python runtime + libs            -> bin\python
#   7. copy the Python license material                  -> bin\python\licenses
#   8. copy the Maven dependency jars                    -> bin\libs
#   9. copy the consolidated Java license texts          -> bin\licenses
#  10. copy the jar and start-http.exe                   -> bin\
#  11. copy LICENSE and THIRD-PARTY-NOTICES.txt          -> bin\
#  12. archive bin as tar.xz (LZMA2, falls back to zip)  -> zip\
#  13. generate the .iss from the template below, then
#      build the installer with Inno Setup               -> .release\.iss_files, exe\
#  14. delete the *.old-* folders
#
# The .iss is NOT a source file and must not be maintained by hand. It is
# generated on every run from installer.iss.template (same folder as this
# script): the template holds the Simplified Chinese UI text and @@...@@
# placeholders, step 13 substitutes them with the actual version, paths and
# license locations. Only the generated copy lands on disk, under
# .release\.iss_files, which .gitignore already covers via .release.
#
# Step 0 guarantees the package never carries stale artifacts: it always ships
# the launcher and the jar built from the current sources. Pass -SkipBuild to
# package whatever already sits in .runtime, or -SkipLauncher to rebuild only
# the jar and keep the existing .runtime\start-http.exe.
#
# Any failure removes the new bin / zip / exe and restores the previous ones.
# A failure in step 0 leaves .release completely untouched.
#
# Usage:
#   make_release_env.ps1 [-Ai] [-Iscc <path>] [-LauncherScript <path>]
#                        [-BuildScript <path>] [-SkipBuild] [-SkipLauncher]
#                        [-SkipInstaller] [-SkipZip]
#
#   -Ai             automation mode: never prompt, no final pause
#   -Iscc           Inno Setup compiler path (default: D:\Soft\Inno_Setup_7\ISCC.exe)
#   -LauncherScript launcher build script to run first
#                   (default: <project root>\script\compile_start\compile_start_exe.bat)
#   -BuildScript    project build script to run after the launcher
#                   (default: <project root>\script\build_jar\build.bat)
#   -SkipBuild      package the existing artifacts, rebuild neither of them
#   -SkipLauncher   keep the existing start-http.exe, rebuild only the jar
#   -SkipInstaller  build bin and zip only, do not build the installer
#   -SkipZip        build bin and installer only, do not build the zip
#
# NOTE: the build overwrites .runtime\dlqq_mcp_server.jar. If an MCP server
#       process is running from that jar, its JAR watcher notices the change
#       and shuts the server down, so prefer running this from a terminal.
#
# RULE: this file must stay pure ASCII (no BOM, no non-ASCII characters).
#       PowerShell 5.1 decodes a BOM-less script with the ANSI code page, so any
#       Chinese text here would be garbled. All localized installer text belongs
#       in installer.iss.template, which IS UTF-8 with a BOM.
# ============================================================

[CmdletBinding()]
param(
    [switch]$Ai,
    [string]$Iscc = 'D:\Soft\Inno_Setup_7\ISCC.exe',
    [string]$LauncherScript = '',
    [string]$BuildScript = '',
    [switch]$SkipBuild,
    [switch]$SkipLauncher,
    [switch]$SkipInstaller,
    [switch]$SkipZip
)

$ErrorActionPreference = 'Stop'
$script:ExitCode = 0

Add-Type -AssemblyName System.IO.Compression | Out-Null
Add-Type -AssemblyName System.IO.Compression.FileSystem | Out-Null

# ------------------------------------------------------------
# layout
# ------------------------------------------------------------
$ScriptDir  = Split-Path -Parent $MyInvocation.MyCommand.Path
$ProjectDir = Split-Path -Parent (Split-Path -Parent $ScriptDir)
$RuntimeDir = Join-Path $ProjectDir '.runtime'
$ReleaseBase = Join-Path $ProjectDir '.release'
$PomPath    = Join-Path $ProjectDir 'pom.xml'
# The .iss is a generated artifact, never a checked-in source file: this script
# writes it from an embedded template right before calling ISCC. It belongs
# next to the release output, not in a scratch folder, so keep it under
# .release and out of version control together with the packages it builds.
$IssDir     = Join-Path $ReleaseBase '.iss_files'

# Modules shipped in the trimmed JRE. Everything the server, the Swing
# console, the PDF/Office stack and JNA need, minus compiler and tooling.
$JreModules = @(
    'java.base',
    'java.desktop',
    'java.instrument',
    'java.logging',
    'java.management',
    'java.naming',
    'java.net.http',
    'java.prefs',
    'java.scripting',
    'java.security.jgss',
    'java.security.sasl',
    'java.sql',
    'java.sql.rowset',
    'java.transaction.xa',
    'java.xml',
    'java.xml.crypto',
    'jdk.charsets',
    'jdk.crypto.cryptoki',
    'jdk.crypto.ec',
    'jdk.crypto.mscapi',
    'jdk.localedata',
    'jdk.management',
    'jdk.naming.dns',
    'jdk.httpserver',
    'jdk.net',
    'jdk.nio.mapmode',
    'jdk.security.auth',
    'jdk.security.jgss',
    'jdk.unsupported',
    'jdk.unsupported.desktop',
    'jdk.xml.dom',
    'jdk.zipfs'
)

# Directories removed from the copied Python runtime.
# Everything listed here is unrelated to the BLE backend: no GUI toolkit,
# no build tooling, no test suites, no packaging internals.
$PythonExcludeDirs = @(
    'tcl',
    'Scripts',
    'include',
    'libs',
    'Lib\tkinter',
    'Lib\idlelib',
    'Lib\turtledemo',
    'Lib\turtle.py',
    'Lib\test',
    'Lib\ensurepip',
    'Lib\venv',
    'Lib\lib2to3',
    'Lib\__phello__',
    'Lib\wsgiref',
    'Lib\xmlrpc',
    'Lib\curses',
    'Lib\dbm',
    'Lib\unittest',
    'Lib\site-packages\pip',
    'Lib\site-packages\PIL',
    'Lib\site-packages\ttkbootstrap',
    'Lib\site-packages\ttkcreator'
)

# Glob patterns removed from the copied Python runtime.
# NOTE: a pattern also matches any path that has a parent segment matching it,
# so "Lib\site-packages\pip-*.dist-info" drops the whole dist-info tree.
$PythonExcludePatterns = @(
    'Lib\site-packages\pip-*.dist-info',
    'Lib\site-packages\pillow-*.dist-info',
    'Lib\site-packages\ttkbootstrap-*.dist-info',
    'Lib\site-packages\__pycache__',
    'DLLs\_test*.pyd',
    'DLLs\_ctypes_test.pyd',
    'DLLs\_tkinter.pyd',
    'DLLs\tcl9*.dll',
    'DLLs\tk9*.dll',
    'DLLs\_tkinter_d.lib',
    'NEWS.txt',
    '**\__pycache__'
)

# ------------------------------------------------------------
# helpers
# ------------------------------------------------------------
function Write-Step([string]$Text) { Write-Host "[*] $Text" -ForegroundColor Cyan }
function Write-Ok([string]$Text)   { Write-Host "[OK] $Text" -ForegroundColor Green }
function Write-Warn([string]$Text) { Write-Host "[!] $Text" -ForegroundColor Yellow }
function Write-Fail([string]$Text) { Write-Host "[X] $Text" -ForegroundColor Red }

function Write-TextFile([string]$Path, [string]$Text) {
    [IO.File]::WriteAllText($Path, $Text, [Text.UTF8Encoding]::new($false))
}

# Same as Write-TextFile but emits a UTF-8 BOM. Inno Setup expects a BOM to
# recognize a UTF-8 .iss reliably: recent versions auto-detect, older ones fall
# back to the ANSI code page and mangle non-ASCII characters such as the
# Simplified Chinese application name.
function Write-TextFileBom([string]$Path, [string]$Text) {
    [IO.File]::WriteAllText($Path, $Text, [Text.UTF8Encoding]::new($true))
}

function Get-DirStats([string]$Path) {
    $files = Get-ChildItem -LiteralPath $Path -Recurse -File -ErrorAction SilentlyContinue
    $count = ($files | Measure-Object).Count
    $bytes = ($files | Measure-Object -Property Length -Sum).Sum
    if ($null -eq $bytes) { $bytes = 0 }
    [pscustomobject]@{
        Count = $count
        Bytes = [int64]$bytes
        MB    = [math]::Round($bytes / 1MB, 1)
    }
}

function Ensure-Dir([string]$Path) {
    if (-not (Test-Path -LiteralPath $Path)) {
        New-Item -ItemType Directory -Path $Path -Force | Out-Null
    }
}

# Copy one file and keep its timestamp. Source files under the JDK legal\
# directory are read-only, so the attribute is cleared before touching the
# timestamp; a failed timestamp update is never fatal.
function Copy-OneFile([string]$From, [string]$To) {
    [IO.File]::Copy($From, $To, $true)
    $attrs = [IO.File]::GetAttributes($To)
    if (($attrs -band [IO.FileAttributes]::ReadOnly) -ne 0) {
        [IO.File]::SetAttributes($To, ($attrs -bxor [IO.FileAttributes]::ReadOnly))
    }
    try {
        [IO.File]::SetLastWriteTime($To, [IO.File]::GetLastWriteTime($From))
    } catch {
        # timestamps are cosmetic, never fail the build because of them
    }
}

function Copy-Tree([string]$From, [string]$To) {
    Ensure-Dir $To
    $rootLength = (Resolve-Path -LiteralPath $From).Path.Length + 1
    Get-ChildItem -LiteralPath $From -Recurse -Force | ForEach-Object {
        $relative = $_.FullName.Substring($rootLength)
        $destPath = Join-Path $To $relative
        if ($_.PSIsContainer) {
            Ensure-Dir $destPath
        } else {
            Ensure-Dir (Split-Path -Parent $destPath)
            Copy-OneFile $_.FullName $destPath
        }
    }
}

function Remove-Quiet([string]$Path) {
    if (-not (Test-Path -LiteralPath $Path)) { return }
    try {
        Remove-Item -LiteralPath $Path -Recurse -Force -ErrorAction Stop
    } catch {
        Write-Warn "Could not remove: $Path"
        Write-Warn $_.Exception.Message
    }
}

# Decide whether a relative path must be skipped.
# Two rules:
#   1. exact directory match, or anything below it (ExcludeDir)
#   2. glob match on the path itself OR on any parent segment (ExcludePattern)
# Rule 2 is essential: Get-ChildItem -Recurse lists every entry at once, so
# skipping a directory does not stop its children from being visited. Without
# the parent check, "Lib\site-packages\pip-*.dist-info" would skip the folder
# but copying "...\pip-26.2.2.dist-info\METADATA" would recreate it.
function Test-Excluded([string]$Relative, [string[]]$ExcludeDir, [string[]]$ExcludePattern) {
    foreach ($excluded in $ExcludeDir) {
        if ($Relative -eq $excluded -or $Relative.StartsWith($excluded + '\')) {
            return $true
        }
    }

    $segments = $Relative.Split('\')
    for ($count = 1; $count -le $segments.Length; $count++) {
        $candidate = ($segments[0..($count - 1)] -join '\')
        foreach ($pattern in $ExcludePattern) {
            if ($candidate -like $pattern) {
                return $true
            }
        }
    }

    return $false
}

# Copy a tree while skipping the given relative paths and glob patterns.
function Copy-TreeFiltered([string]$From, [string]$To, [string[]]$ExcludeDir, [string[]]$ExcludePattern) {
    Ensure-Dir $To
    $rootLength = (Resolve-Path -LiteralPath $From).Path.Length + 1
    Get-ChildItem -LiteralPath $From -Recurse -Force | ForEach-Object {
        $relative = $_.FullName.Substring($rootLength)

        if (Test-Excluded $relative $ExcludeDir $ExcludePattern) {
            return
        }

        $destPath = Join-Path $To $relative
        if ($_.PSIsContainer) {
            Ensure-Dir $destPath
        } else {
            Ensure-Dir (Split-Path -Parent $destPath)
            Copy-OneFile $_.FullName $destPath
        }
    }
}

# ------------------------------------------------------------
# rollback bookkeeping
# ------------------------------------------------------------
$Stamp      = Get-Date -Format 'yyyyMMdd-HHmmss'
$PrevBin    = $null
$PrevZip    = $null
$PrevExe    = $null
$NewBin     = $null
$NewZip     = $null
$NewExe     = $null
$Version    = $null
$Package    = $null
$ReleaseDir = $null

function Invoke-Rollback {
    Write-Warn 'Rolling back...'
    foreach ($dir in @($NewExe, $NewZip, $NewBin)) {
        if ($dir) { Remove-Quiet $dir }
    }
    foreach ($pair in @(
        @{ Old = $PrevBin; New = $NewBin },
        @{ Old = $PrevZip; New = $NewZip },
        @{ Old = $PrevExe; New = $NewExe }
    )) {
        if ($pair.Old -and (Test-Path -LiteralPath $pair.Old)) {
            if ($pair.New -and (Test-Path -LiteralPath $pair.New)) {
                Remove-Quiet $pair.New
            }
            try {
                Move-Item -LiteralPath $pair.Old -Destination $pair.New -ErrorAction Stop
                Write-Warn "Restored: $($pair.New)"
            } catch {
                Write-Fail "Could not restore $($pair.Old) -> $($pair.New)"
                Write-Fail $_.Exception.Message
            }
        }
    }
}

# ------------------------------------------------------------
# main
# ------------------------------------------------------------
Write-Host ''
Write-Host '============================================================'
Write-Host ' dlqq-mcp-server - build release package'
Write-Host '============================================================'
Write-Host ''

try {
    # ---- 0. build the launcher, then the project -----------
    # Never ship stale artifacts: rebuild start-http.exe and the jar from the
    # current sources before anything under .release is touched. Both scripts
    # are called with -ai so they skip the final pause; build.bat also keeps
    # the existing .runtime\libs jars, which lets the server keep running
    # while its jar is replaced.
    #
    # The launcher has to be rebuilt first: make_release copies
    # .runtime\start-http.exe into bin\ and refuses to run when it is missing,
    # so a stale exe would otherwise be packaged silently.
    $LauncherScriptPath = if ($LauncherScript) { $LauncherScript } else {
        Join-Path $ProjectDir 'script\compile_start\compile_start_exe.bat'
    }
    $BuildScriptPath = if ($BuildScript) { $BuildScript } else {
        Join-Path $ProjectDir 'script\build_jar\build.bat'
    }
    if ($SkipBuild) {
        Write-Warn 'Skipping the launcher and jar builds (-SkipBuild): the existing artifacts are packaged as is.'
    } else {
        if ($SkipLauncher) {
            Write-Warn 'Skipping the launcher build (-SkipLauncher): the existing start-http.exe is packaged as is.'
        } else {
            if (-not (Test-Path -LiteralPath $LauncherScriptPath)) {
                throw "Launcher build script not found: $LauncherScriptPath. Pass -LauncherScript <path> to use another one, or -SkipLauncher to package the existing start-http.exe."
            }
            Write-Step "Building the launcher -> $LauncherScriptPath"
            & $LauncherScriptPath -ai
            if ($LASTEXITCODE -ne 0) {
                throw "The launcher build failed with exit code $LASTEXITCODE. Nothing was packaged."
            }
            Write-Ok 'Launcher built, .runtime\start-http.exe is up to date.'
            Write-Host ''
        }

        if (-not (Test-Path -LiteralPath $BuildScriptPath)) {
            throw "Build script not found: $BuildScriptPath. Pass -BuildScript <path> to use another one, or -SkipBuild to package the existing jar."
        }
        Write-Step "Building the project -> $BuildScriptPath"
        & $BuildScriptPath -ai
        if ($LASTEXITCODE -ne 0) {
            throw "The build failed with exit code $LASTEXITCODE. Nothing was packaged."
        }
        Write-Ok 'Build finished, .runtime is up to date.'
        Write-Host ''
    }

    # ---- 1. version from pom.xml ---------------------------
    if (-not (Test-Path -LiteralPath $PomPath)) {
        throw "pom.xml not found: $PomPath"
    }
    $pomText = Get-Content -LiteralPath $PomPath -Raw
    if ($pomText -notmatch '<revision>\s*([^<]+?)\s*</revision>') {
        throw 'Could not read <revision> from pom.xml.'
    }
    $Version = $Matches[1]
    $Package = "dmsjs-$Version"
    $ReleaseDir = Join-Path $ReleaseBase $Package

    $NewBin = Join-Path $ReleaseDir 'bin'
    $NewZip = Join-Path $ReleaseDir 'zip'
    $NewExe = Join-Path $ReleaseDir 'exe'
    $PrevBin = Join-Path $ReleaseDir "bin.old-$Stamp"
    $PrevZip = Join-Path $ReleaseDir "zip.old-$Stamp"
    $PrevExe = Join-Path $ReleaseDir "exe.old-$Stamp"

    Write-Step "Project  : $ProjectDir"
    Write-Step "Version  : $Version"
    Write-Step "Package  : $Package"
    Write-Step "Release  : $ReleaseDir"
    Write-Host ''

    # ---- 2. validate inputs --------------------------------
    $JavaHome  = Join-Path $RuntimeDir 'java'
    $JlinkExe  = Join-Path $JavaHome 'bin\jlink.exe'
    $JmodsDir  = Join-Path $JavaHome 'jmods'
    $PyRuntime = Join-Path $RuntimeDir 'python'
    $LibsDir   = Join-Path $RuntimeDir 'libs'
    $JarFile   = Join-Path $RuntimeDir 'dlqq_mcp_server.jar'
    $ExeFile   = Join-Path $RuntimeDir 'start-http.exe'
    $Notices   = Join-Path $ProjectDir 'THIRD-PARTY-NOTICES.txt'
    $ProjectLicense = Join-Path $ProjectDir 'LICENSE'

    foreach ($required in @(
        @{ Path = $JlinkExe; Name = 'jlink' },
        @{ Path = $JmodsDir; Name = 'jmods directory' },
        @{ Path = (Join-Path $PyRuntime 'python.exe'); Name = 'Python runtime' },
        @{ Path = $LibsDir; Name = 'dependency jars' },
        @{ Path = $JarFile; Name = 'dlqq_mcp_server.jar' },
        @{ Path = $ExeFile; Name = 'start-http.exe' },
        @{ Path = $Notices; Name = 'THIRD-PARTY-NOTICES.txt' },
        @{ Path = $ProjectLicense; Name = 'LICENSE' }
    )) {
        if (-not (Test-Path -LiteralPath $required.Path)) {
            throw "Missing $($required.Name): $($required.Path)"
        }
    }
    Write-Ok 'All required inputs are present.'

    # ---- 3. move the previous package aside ----------------
    Ensure-Dir $ReleaseDir
    foreach ($pair in @(
        @{ Live = $NewBin; Old = $PrevBin },
        @{ Live = $NewZip; Old = $PrevZip },
        @{ Live = $NewExe; Old = $PrevExe }
    )) {
        if (Test-Path -LiteralPath $pair.Live) {
            Write-Step "Renaming: $($pair.Live) -> $($pair.Old)"
            Move-Item -LiteralPath $pair.Live -Destination $pair.Old -ErrorAction Stop
        }
    }

    # ---- 4. create the fresh directories -------------------
    Ensure-Dir $NewBin
    Ensure-Dir $NewZip
    Ensure-Dir $NewExe
    Write-Ok 'Created bin / zip / exe.'

    # ---- 5. minimal JRE -----------------------------------
    $BinJava = Join-Path $NewBin 'java'
    Write-Step "Generating the minimal JRE with jlink -> $BinJava"
    $jlinkArgs = @(
        '--module-path', $JmodsDir,
        '--add-modules', ($JreModules -join ','),
        '--output', $BinJava,
        '--strip-debug',
        '--no-man-pages',
        '--no-header-files',
        '--compress=zip-6'
    )
    & $JlinkExe @jlinkArgs
    if ($LASTEXITCODE -ne 0) {
        Write-Warn 'jlink failed with --compress=zip-6, retrying without compression...'
        Remove-Quiet $BinJava
        $jlinkArgs = @(
            '--module-path', $JmodsDir,
            '--add-modules', ($JreModules -join ','),
            '--output', $BinJava,
            '--strip-debug',
            '--no-man-pages',
            '--no-header-files'
        )
        & $JlinkExe @jlinkArgs
        if ($LASTEXITCODE -ne 0) {
            throw 'jlink failed. See the output above.'
        }
    }
    $jreStats = Get-DirStats $BinJava
    Write-Ok ("JRE built: {0} files, {1} MB." -f $jreStats.Count, $jreStats.MB)

    # ---- 6. Java license material -------------------------
    Write-Step 'Adding the Java license material...'
    $SrcLegal = Join-Path $JavaHome 'legal'
    if (Test-Path -LiteralPath $SrcLegal) {
        Copy-Tree $SrcLegal (Join-Path $BinJava 'legal')
        Write-Ok 'Copied legal\.'
    } else {
        Write-Warn "No legal directory in the JDK: $SrcLegal"
    }
    $BaseLicense = Join-Path $SrcLegal 'java.base\LICENSE'
    $TopLicense = Join-Path $BinJava 'LICENSE'
    if (Test-Path -LiteralPath $BaseLicense) {
        Write-TextFile $TopLicense @"
This Java runtime is a trimmed image generated with jlink from the JDK that
ships with this product (Microsoft Build of OpenJDK).

The complete license texts are under the legal\ directory:
  legal\java.base\LICENSE                  GNU General Public License v2
  legal\java.base\ASSEMBLY_EXCEPTION       Classpath exception
  legal\java.base\ADDITIONAL_LICENSE_INFO  Additional licensing information
  legal\<module>\...                       Per-module notices

The file legal\java.base\LICENSE is reproduced verbatim below.

--------------------------------------------------------------------------
$([IO.File]::ReadAllText($BaseLicense))
"@
        Write-Ok 'Added java\LICENSE with the GPLv2 text.'
    } else {
        Write-Warn "No java.base LICENSE found: $BaseLicense"
    }

    # ---- 7. minimal Python runtime ------------------------
    $BinPython = Join-Path $NewBin 'python'
    Write-Step "Copying the minimal Python runtime -> $BinPython"
    Copy-TreeFiltered $PyRuntime $BinPython $PythonExcludeDirs $PythonExcludePatterns
    $pyStats = Get-DirStats $BinPython
    Write-Ok ("Python copied: {0} files, {1} MB." -f $pyStats.Count, $pyStats.MB)

    $BinPyExe = Join-Path $BinPython 'python.exe'
    if (-not (Test-Path -LiteralPath $BinPyExe)) {
        throw "The trimmed Python runtime is broken, python.exe is missing: $BinPyExe"
    }
    # -B: never write .pyc files. Without it, starting the interpreter during
    # this smoke test recreates Lib\encodings\__pycache__ and Lib\__pycache__
    # inside the package we just cleaned.
    $trimmedVersion = & $BinPyExe -B -c "import sys;print(sys.version.split()[0])" 2>&1
    Write-Ok "Trimmed interpreter starts: Python $trimmedVersion"

    # Belt and braces: drop any __pycache__ that still slipped in.
    Get-ChildItem -LiteralPath $BinPython -Recurse -Directory -Filter '__pycache__' -Force -ErrorAction SilentlyContinue |
        ForEach-Object { Remove-Quiet $_.FullName }
    Write-Ok 'Removed any __pycache__ left in the package.'

    # ---- 8. Python license material -----------------------
    Write-Step 'Adding the Python license material...'
    $PyLicenses = Join-Path $PyRuntime 'licenses'
    if (Test-Path -LiteralPath $PyLicenses) {
        Copy-Tree $PyLicenses (Join-Path $BinPython 'licenses')
        Write-Ok 'Copied python\licenses\.'
    } else {
        Write-Warn "No licenses directory in the Python runtime: $PyLicenses"
    }

    # pip itself is removed from the trimmed runtime, so its license folder must
    # not stay behind either: keeping it would describe a component that is not
    # actually shipped.
    $StalePipLicenses = Join-Path $BinPython 'licenses\pip'
    if (Test-Path -LiteralPath $StalePipLicenses) {
        Remove-Quiet $StalePipLicenses
        Write-Ok 'Removed python\licenses\pip (pip is not shipped).'
    }

    # Native libraries inside CPython (OpenSSL, libffi, SQLite, zlib, expat,
    # mpdecimal, liblzma, zstd, Unicode) are NOT covered by the PSF license.
    # The consolidated notice lives in the project licenses\ directory; place a
    # copy next to the interpreter so it is found without leaving python\.
    $BundledLibsNotice = Join-Path $ProjectDir 'licenses\PYTHON-BUNDLED-LIBS.txt'
    if (-not (Test-Path -LiteralPath $BundledLibsNotice)) {
        throw "The CPython bundled-library notice is missing: $BundledLibsNotice"
    }
    Ensure-Dir (Join-Path $BinPython 'licenses')
    [IO.File]::Copy($BundledLibsNotice, (Join-Path $BinPython 'licenses\PYTHON-BUNDLED-LIBS.txt'), $true)
    Write-Ok 'Copied python\licenses\PYTHON-BUNDLED-LIBS.txt.'

    $PyLicenseFile = Join-Path $PyRuntime 'LICENSE.txt'
    if (Test-Path -LiteralPath $PyLicenseFile) {
        [IO.File]::Copy($PyLicenseFile, (Join-Path $BinPython 'LICENSE.txt'), $true)
        Write-Ok 'Copied python\LICENSE.txt.'
    } else {
        Write-Warn "No LICENSE.txt in the Python runtime: $PyLicenseFile"
    }

    # Collect the licenses that ship inside each installed distribution.
    $SitePackages = Join-Path $BinPython 'Lib\site-packages'
    if (Test-Path -LiteralPath $SitePackages) {
        Ensure-Dir (Join-Path $BinPython 'licenses')
        Get-ChildItem -LiteralPath $SitePackages -Directory -Filter '*.dist-info' | ForEach-Object {
            $distInfo = $_
            $distName = $distInfo.Name -replace '-[^-]+\.dist-info$', ''
            $targets = @(
                (Join-Path $distInfo.FullName 'LICENSE'),
                (Join-Path $distInfo.FullName 'LICENSE.txt'),
                (Join-Path $distInfo.FullName 'LICENSE.md'),
                (Join-Path $distInfo.FullName 'COPYING'),
                (Join-Path $distInfo.FullName 'licenses')
            )
            foreach ($target in $targets) {
                if (Test-Path -LiteralPath $target) {
                    if ((Get-Item -LiteralPath $target).PSIsContainer) {
                        Copy-Tree $target (Join-Path $BinPython "licenses\$distName")
                    } else {
                        $extension = [IO.Path]::GetExtension($target)
                        [IO.File]::Copy($target, (Join-Path $BinPython "licenses\$distName-LICENSE$extension"), $true)
                    }
                }
            }
        }
        Write-Ok 'Collected the per-package licenses from *.dist-info.'
    }

    # ---- 9. dependency jars --------------------------------
    $BinLibs = Join-Path $NewBin 'libs'
    Write-Step "Copying the dependency jars -> $BinLibs"
    Copy-Tree $LibsDir $BinLibs
    $libStats = Get-DirStats $BinLibs
    Write-Ok ("Copied {0} jars ({1} MB)." -f $libStats.Count, $libStats.MB)

    # ---- 10. consolidated Java license texts --------------
    # The texts are build input, not a runtime asset, so accept them from the
    # project root first and from .runtime second.
    $SrcLicenses = Join-Path $ProjectDir 'licenses'
    if (-not (Test-Path -LiteralPath $SrcLicenses)) {
        $SrcLicenses = Join-Path $RuntimeDir 'licenses'
    }
    if (Test-Path -LiteralPath $SrcLicenses) {
        Write-Step 'Copying the consolidated Java license texts...'
        Copy-Tree $SrcLicenses (Join-Path $NewBin 'licenses')
        Write-Ok "Copied licenses\ from $SrcLicenses"
    } else {
        throw "The consolidated Java license texts were not found. Expected either: $(Join-Path $ProjectDir 'licenses') or $(Join-Path $RuntimeDir 'licenses')"
    }

    # ---- 11. jar, launcher, project license, notices ------
    Write-Step 'Copying the jar, the launcher and the project license files...'
    [IO.File]::Copy($JarFile, (Join-Path $NewBin 'dlqq_mcp_server.jar'), $true)
    [IO.File]::Copy($ExeFile, (Join-Path $NewBin 'start-http.exe'), $true)
    [IO.File]::Copy($ProjectLicense, (Join-Path $NewBin 'LICENSE'), $true)
    [IO.File]::Copy($Notices, (Join-Path $NewBin 'THIRD-PARTY-NOTICES.txt'), $true)
    Write-Ok 'Copied.'

    $binStats = Get-DirStats $NewBin
    Write-Host ''
    Write-Ok ("Payload ready: {0} files, {1} MB." -f $binStats.Count, $binStats.MB)

    # ---- 12. compressed archive ----------------------------
    # tar.xz (LZMA2) compresses noticeably better than zip deflate: the JRE
    # modules, the jars and the native DLLs are already compressed, so only
    # the LZMA2 dictionary still wins on the remaining plain data.
    # bsdtar (shipped with Windows 10 1803+) provides the xz codec, so no
    # external tool is required. When tar is unavailable fall back to zip.
    $XzPath = Join-Path $NewZip "$Package-win-x86_64-bin.tar.xz"
    $ZipPath = Join-Path $NewZip "$Package-win-x86_64-bin.zip"
    if ($SkipZip) {
        Write-Warn 'Skipping the archive (-SkipZip).'
    } else {
        $TarExe = (Get-Command tar.exe -ErrorAction SilentlyContinue)
        if ($TarExe) {
            Write-Step "Creating the tar.xz archive -> $XzPath"
            if (Test-Path -LiteralPath $XzPath) { Remove-Item -LiteralPath $XzPath -Force }

            # bsdtar cannot rewrite member paths, so the payload folder is
            # renamed to the package name for the duration of the archive.
            $StagePath = Join-Path $ReleaseDir $Package
            $renamed = $false
            try {
                Move-Item -LiteralPath $NewBin -Destination $StagePath -ErrorAction Stop
                $renamed = $true
                & $TarExe.Source -cJf $XzPath -C $ReleaseDir $Package
                if ($LASTEXITCODE -ne 0) {
                    throw "tar failed with exit code $LASTEXITCODE."
                }
            } finally {
                if ($renamed -and (Test-Path -LiteralPath $StagePath)) {
                    Move-Item -LiteralPath $StagePath -Destination $NewBin -ErrorAction Stop
                }
            }

            if (-not (Test-Path -LiteralPath $XzPath)) {
                throw "The archive was not produced: $XzPath"
            }
            $xzSize = [math]::Round((Get-Item -LiteralPath $XzPath).Length / 1MB, 1)
            Write-Ok "tar.xz created: $xzSize MB"
        } else {
            Write-Warn 'tar.exe is unavailable, falling back to zip.'

            Write-Step "Creating the zip -> $ZipPath"
            if (Test-Path -LiteralPath $ZipPath) { Remove-Item -LiteralPath $ZipPath -Force }

            $binRootLength = (Resolve-Path -LiteralPath $NewBin).Path.Length + 1
            $archive = [IO.Compression.ZipFile]::Open($ZipPath, 'Create')
            try {
                Get-ChildItem -LiteralPath $NewBin -Recurse -File | ForEach-Object {
                    $relative = $_.FullName.Substring($binRootLength) -replace '\\', '/'
                    $entryName = "$Package/$relative"
                    [void][IO.Compression.ZipFileExtensions]::CreateEntryFromFile(
                        $archive, $_.FullName, $entryName, [IO.Compression.CompressionLevel]::Optimal)
                }
            } finally {
                $archive.Dispose()
            }
            $zipSize = [math]::Round((Get-Item -LiteralPath $ZipPath).Length / 1MB, 1)
            Write-Ok "Zip created: $zipSize MB"
        }
    }
    # ---- 13. installer ------------------------------------
    $InstallerPath = Join-Path $NewExe "$Package-win-x86_64-installer.exe"
    if ($SkipInstaller) {
        Write-Warn 'Skipping the installer (-SkipInstaller).'
    } else {
        if (-not (Test-Path -LiteralPath $Iscc)) {
            throw "Inno Setup compiler not found: $Iscc`nPass -Iscc <path> or install Inno Setup."
        }

        Write-Step 'Generating the Inno Setup script...'
        Ensure-Dir $IssDir
        $IssPath = Join-Path $IssDir "$Package-installer.iss"
        $DefaultInstallDir = "D:\Soft\dlqq\dmsjs\$Version"

        # Inno Setup needs a real .ico file for the installer icon; it cannot
        # extract one from an exe. logo.ico is the launcher icon build input.
        $IconFile = Join-Path $ProjectDir 'script\compile_start\logo.ico'
        if (-not (Test-Path -LiteralPath $IconFile)) {
            throw "Icon file not found: $IconFile"
        }

        # Simplified Chinese wizard UI; the .isl ships with Inno Setup itself.
        $LangDir = Join-Path (Split-Path -Parent $Iscc) 'Languages'
        $LangFile = Join-Path $LangDir 'ChineseSimplified.isl'
        if (-not (Test-Path -LiteralPath $LangFile)) {
            throw "Inno Setup language file not found: $LangFile"
        }

        # The installer script lives in a separate template file: it carries the
        # Simplified Chinese UI text, which must never appear in this script
        # (PowerShell 5.1 decodes a BOM-less .ps1 with the ANSI code page and
        # would garble it). Read the template, substitute the placeholders, then
        # write the result out below.
        $IssTemplate = Join-Path $ScriptDir 'installer.iss.template'
        if (-not (Test-Path -LiteralPath $IssTemplate)) {
            throw "Installer template not found: $IssTemplate"
        }
        $issText = [IO.File]::ReadAllText($IssTemplate, [Text.UTF8Encoding]::new($false))

        # Inno Setup wants a four-part numeric version in the file resource.
        # The package version can carry a pre-release suffix, so map
        # v0.1.0-alpha.3 -> 0.1.0.3 and plain v0.1.0 -> 0.1.0.0.
        $FileVersion = '0.0.0.0'
        if ($Version -match '^v?(\d+)\.(\d+)\.(\d+)(?:-[A-Za-z]+\.?(\d+))?$') {
            $pre = 0
            if ($Matches[4]) {
                $pre = [int]$Matches[4]
            }
            $FileVersion = "$($Matches[1]).$($Matches[2]).$($Matches[3]).$pre"
        } else {
            Write-Warn "Cannot derive a numeric file version from '$Version'; using 0.0.0.0."
        }

        $issText = $issText.Replace('@@VERSION@@', $Version)
        $issText = $issText.Replace('@@FILEVERSION@@', $FileVersion)
        $issText = $issText.Replace('@@SRCDIR@@', $NewBin)
        $issText = $issText.Replace('@@OUTDIR@@', $NewExe)
        $issText = $issText.Replace('@@OUTBASE@@', "$Package-win-x86_64-installer")
        $issText = $issText.Replace('@@ICONFILE@@', $IconFile)
        $issText = $issText.Replace('@@LANGDIR@@', $LangDir)
        $issText = $issText.Replace('@@DEFAULTDIR@@', $DefaultInstallDir)

        # Mark the output as generated: the template is the file to edit.
        $issText = "; Generated from installer.iss.template by make_release_env.ps1.`r`n" +
                   "; Edit the template, not this file.`r`n" +
                   $issText

        Write-TextFileBom $IssPath $issText
        Write-Ok "Inno Setup script: $IssPath"

        Write-Step 'Compiling the installer...'
        & $Iscc "/Q" $IssPath
        if ($LASTEXITCODE -ne 0) {
            throw "ISCC failed with exit code $LASTEXITCODE. See the output above."
        }
        if (-not (Test-Path -LiteralPath $InstallerPath)) {
            throw "The installer was not produced: $InstallerPath"
        }
        $installerSize = [math]::Round((Get-Item -LiteralPath $InstallerPath).Length / 1MB, 1)
        Write-Ok "Installer created: $installerSize MB"
    }

    # ---- 14. drop the previous package --------------------
    # A skipped step leaves its fresh directory empty: restore the previously
    # built artifacts instead of destroying them.
    Write-Step 'Finalizing the package...'
    $restoreList = @()
    if ($SkipZip) { $restoreList += @{ Live = $NewZip; Old = $PrevZip; Label = 'zip' } }
    if ($SkipInstaller) { $restoreList += @{ Live = $NewExe; Old = $PrevExe; Label = 'exe' } }

    foreach ($item in $restoreList) {
        if (Test-Path -LiteralPath $item.Old) {
            if (Test-Path -LiteralPath $item.Live) {
                Remove-Quiet $item.Live
            }
            Move-Item -LiteralPath $item.Old -Destination $item.Live -ErrorAction Stop
            Write-Warn "Kept the previous $($item.Label): $($item.Live)"
        }
    }
    foreach ($old in @($PrevExe, $PrevZip, $PrevBin)) {
        if (Test-Path -LiteralPath $old) {
            Remove-Quiet $old
        }
    }
    Write-Ok 'Previous package cleaned up.'

    Write-Host ''
    Write-Host '============================================================'
    Write-Host ' Done.'
    Write-Host '============================================================'
    Write-Host " Release   : $ReleaseDir"
    Write-Host " Payload   : $NewBin ($($binStats.Count) files, $($binStats.MB) MB)"
    if (-not $SkipZip) {
        if (Test-Path -LiteralPath $XzPath) {
            Write-Host " Archive   : $XzPath"
        } else {
            Write-Host " Archive   : $ZipPath"
        }
    }
    if (-not $SkipInstaller) { Write-Host " Installer : $InstallerPath" }
    Write-Host ''
}
catch {
    Write-Host ''
    Write-Fail $_.Exception.Message
    Invoke-Rollback
    $script:ExitCode = 1
}
finally {
    if (-not $Ai) {
        Write-Host ''
        Read-Host 'Press Enter to continue' | Out-Null
    }
}

exit $script:ExitCode
