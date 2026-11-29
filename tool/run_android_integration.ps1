<#
.SYNOPSIS
  Runs the Android integration tests on an emulator or device and validates
  every output with ffprobe.

.DESCRIPTION
  1. starts tool/fixture_server.py (fixtures out, outputs back in);
  2. runs `flutter drive` with integration_test/<Target> on the device;
  3. while the app is still alive, asks the media resource manager whether the
     app still holds any codec (the leak check);
  4. runs tool/validate_output.py on what the tests uploaded.

  Fixtures must exist (tool/make_fixtures.ps1). Logs go to -LogDirectory.

.EXAMPLE
  .\tool\run_android_integration.ps1
  .\tool\run_android_integration.ps1 -Target smoke_test.dart -Manifest smoke_manifest.json
#>
param(
    [string]$Device = 'emulator-5554',
    [string]$Target = 'normalize_test.dart',
    [string]$Manifest = 'manifest.json',
    [int]$Port = 8765,
    [string]$LogDirectory = 'docs/logs/M1',
    [string]$ApplicationId = 'com.kidgenix.video_normalizer_example'
)

$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
$example = Join-Path $root 'packages/video_normalizer/example'
$outputs = Join-Path $root 'test_outputs/android'
$logs = Join-Path $root $LogDirectory
New-Item -ItemType Directory -Force $logs | Out-Null
$name = [IO.Path]::GetFileNameWithoutExtension($Target)

# Build tools format numbers with the default locale; pin it so that a
# regional format with non-ASCII digits cannot break the Kotlin daemon.
if (-not $env:JAVA_TOOL_OPTIONS) { $env:JAVA_TOOL_OPTIONS = '-Duser.language=en -Duser.country=US' }

$adb = (Get-Command adb -ErrorAction SilentlyContinue).Source
if (-not $adb) {
    $sdk = if ($env:ANDROID_HOME) { $env:ANDROID_HOME } else { Join-Path $env:LOCALAPPDATA 'Android\Sdk' }
    $adb = Join-Path $sdk 'platform-tools\adb.exe'
}
if (-not ((& $adb devices) -match "^$Device\s+device")) {
    Write-Error "Device $Device is not connected. Start the emulator first."
}

# ---- 1. fixture server ----
$server = $null
$alreadyRunning = $false
try { $alreadyRunning = (Invoke-WebRequest -UseBasicParsing "http://127.0.0.1:$Port/health" -TimeoutSec 2).Content -eq 'ok' } catch { }
if (-not $alreadyRunning) {
    $server = Start-Process python -ArgumentList @((Join-Path $PSScriptRoot 'fixture_server.py'), '--port', $Port, '--clean') `
        -PassThru -WindowStyle Hidden -RedirectStandardError (Join-Path $logs "$name.fixture_server.log")
    Start-Sleep -Seconds 2
}

try {
    # ---- 2. the tests ----
    $driveLog = Join-Path $logs "$name.drive.log"
    Push-Location $example
    try {
        cmd /c "flutter drive --driver=test_driver/integration_test.dart --target=integration_test/$Target -d $Device --keep-app-running 2>&1" |
            Tee-Object -FilePath $driveLog
        $driveExit = $LASTEXITCODE
    } finally {
        Pop-Location
    }

    # ---- 3. codec leak check, while the app process is still alive ----
    $leakLog = Join-Path $logs "$name.codec_leak_check.log"
    $appPid = (& $adb -s $Device shell pidof $ApplicationId | Out-String).Trim()
    $dump = (& $adb -s $Device shell dumpsys media.resource_manager | Out-String)
    $held = @()
    if ($appPid) {
        $inApp = $false
        foreach ($line in $dump -split "`r?`n") {
            if ($line -match '^\s*Pid:\s*(\d+)') { $inApp = ($Matches[1] -eq $appPid) }
            elseif ($inApp -and $line -match '^\s*Name:\s*(\S+)') { $held += $Matches[1] }
        }
    }
    @(
        "app pid: $appPid",
        "codecs still held by the app: $($held.Count) $($held -join ', ')",
        '',
        '--- dumpsys media.resource_manager ---',
        $dump
    ) | Set-Content -Encoding utf8 $leakLog
    & $adb -s $Device shell am force-stop $ApplicationId | Out-Null
    Write-Host "Codec leak check: app pid $appPid holds $($held.Count) codec(s) after the run."

    # ---- 4. ffprobe validation on the host ----
    $manifestPath = Join-Path $outputs $Manifest
    $validateExit = 1
    if (Test-Path $manifestPath) {
        if ($Manifest -ne 'manifest.json') { Copy-Item $manifestPath (Join-Path $outputs 'manifest.json') -Force }
        python (Join-Path $PSScriptRoot 'validate_output.py') $outputs --report (Join-Path $logs "$name.ffprobe_report.json") 2>&1 |
            Tee-Object -FilePath (Join-Path $logs "$name.ffprobe.log")
        $validateExit = $LASTEXITCODE
    } else {
        Write-Host "No manifest at $manifestPath; the tests did not finish."
    }
    foreach ($file in 'device.log', 'capabilities.json', $Manifest) {
        $source = Join-Path $outputs $file
        if (Test-Path $source) { Copy-Item $source (Join-Path $logs "$name.$file") -Force }
    }

    Write-Host ''
    Write-Host "flutter drive exit: $driveExit   ffprobe validation exit: $validateExit   codecs held: $($held.Count)"
    if ($driveExit -ne 0 -or $validateExit -ne 0 -or $held.Count -ne 0) { exit 1 }
    exit 0
} finally {
    if ($server) { Stop-Process -Id $server.Id -Force -ErrorAction SilentlyContinue }
}
