<#
.SYNOPSIS
  Builds a release APK of an example app, installs it on a device, lets it
  normalize a set of fixtures by itself, and validates the outputs with ffprobe.

.DESCRIPTION
  The integration tests run debug builds. A release build is different: R8 has
  shrunk and renamed the Kotlin/Java code, and no test framework can be
  attached. This script proves that the release build works:

  1. builds `flutter build apk --release -t integration_test/release_check.dart`
     with -PvnReleaseCheck=true, which adds the INTERNET permission the check
     needs to reach the fixture server (the example's release build has none);
  2. checks the APK for 16 KB page-size compatibility (tool/check_16kb.py);
  3. installs and starts it; the app downloads fixtures from
     tool/fixture_server.py, normalizes them, uploads the outputs and logs
     every step;
  4. waits for the line "DONE pass=<n> fail=<m>";
  5. looks for native-library load failures and crashes in the app's own
     logcat lines;
  6. runs tool/validate_output.py on the uploaded outputs.

  It also records the device's API level and memory page size, so a run on a
  16 KB emulator is evidence for 16 KB compatibility at run time.

.EXAMPLE
  .\tool\run_android_release_check.ps1
  .\tool\run_android_release_check.ps1 -Device emulator-5556 -Label android-release-16k
  # A physical device reaches the fixture server through a reverse port forward:
  adb reverse tcp:8765 tcp:8765
  .\tool\run_android_release_check.ps1 -Device <serial> -Label android-release-phone -FixtureServer http://127.0.0.1:8765
#>
param(
    [string]$Device = 'emulator-5554',
    [string]$Project = 'packages/video_normalizer/example',
    [string]$Label = 'android-release',
    [int]$Port = 8765,
    [string]$FixtureServer = '',
    [string]$LogDirectory = 'docs/logs/M1',
    [string]$ApplicationId = 'com.kidgenix.video_normalizer_example',
    [int]$TimeoutSeconds = 1200,
    [switch]$SkipBuild
)

$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
$projectDirectory = Join-Path $root $Project
$outputs = Join-Path $root "test_outputs/$Label"
$logs = Join-Path $root $LogDirectory
New-Item -ItemType Directory -Force $logs | Out-Null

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

# The entry point lives in the canonical example; other consumer projects
# build the same file through a relative path.
$entryPoint = Join-Path $root 'packages/video_normalizer/example/integration_test/release_check.dart'
Push-Location $projectDirectory
try { $target = (Resolve-Path -Relative $entryPoint) -replace '\\', '/' } finally { Pop-Location }

# ---- fixture server ----
$server = $null
$alreadyRunning = $false
try { $alreadyRunning = (Invoke-WebRequest -UseBasicParsing "http://127.0.0.1:$Port/health" -TimeoutSec 2).Content -eq 'ok' } catch { }
if (-not $alreadyRunning) {
    $server = Start-Process python -ArgumentList @((Join-Path $PSScriptRoot 'fixture_server.py'), '--port', $Port) `
        -PassThru -WindowStyle Hidden -RedirectStandardError (Join-Path $logs "$Label.fixture_server.log")
    Start-Sleep -Seconds 2
}

try {
    # ---- 1. build ----
    $apk = Join-Path $projectDirectory 'build/app/outputs/flutter-apk/app-release.apk'
    if (-not $SkipBuild) {
        $buildLog = Join-Path $logs "$Label.build.log"
        Push-Location $projectDirectory
        try {
            $serverDefine = if ($FixtureServer) { "--dart-define=FIXTURE_SERVER=$FixtureServer" } else { '' }
            cmd /c "flutter build apk --release -t $target --dart-define=OUTPUT_LABEL=$Label $serverDefine --android-project-arg=vnReleaseCheck=true 2>&1" |
                Tee-Object -FilePath $buildLog | Select-Object -Last 3
            if ($LASTEXITCODE -ne 0) { Write-Error "The release build failed; see $buildLog" }
        } finally {
            Pop-Location
        }
    }
    if (-not (Test-Path $apk)) { Write-Error "No APK at $apk" }

    # ---- 2. static 16 KB check ----
    python (Join-Path $PSScriptRoot 'check_16kb.py') $apk 2>&1 |
        Tee-Object -FilePath (Join-Path $logs "$Label.check_16kb.log") | Select-Object -Last 2
    $alignmentExit = $LASTEXITCODE

    # ---- 3. install and start ----
    $sdkLevel = (& $adb -s $Device shell getprop ro.build.version.sdk | Out-String).Trim()
    $release = (& $adb -s $Device shell getprop ro.build.version.release | Out-String).Trim()
    $pageSize = (& $adb -s $Device shell getconf PAGE_SIZE | Out-String).Trim()
    $abi = (& $adb -s $Device shell getprop ro.product.cpu.abi | Out-String).Trim()
    Write-Host "Device $Device : Android $release (API $sdkLevel), $abi, page size $pageSize"

    if (Test-Path $outputs) { Get-ChildItem $outputs -File | Remove-Item -Force }
    & $adb -s $Device shell am force-stop $ApplicationId | Out-Null
    & $adb -s $Device uninstall $ApplicationId 2>$null | Out-Null
    $install = (& $adb -s $Device install -r $apk 2>&1 | Out-String).Trim()
    if ($install -notmatch 'Success') { Write-Error "adb install failed: $install" }
    & $adb -s $Device logcat -c
    & $adb -s $Device shell am start -n "$ApplicationId/.MainActivity" | Out-Null

    # Record the app's own log lines from now on. A dump at the end is not
    # enough: on a chatty system image the log buffer wraps within a minute.
    $appPid = ''
    foreach ($attempt in 1..20) {
        $appPid = (& $adb -s $Device shell pidof $ApplicationId | Out-String).Trim()
        if ($appPid) { break }
        Start-Sleep -Milliseconds 500
    }
    $logcat = Join-Path $logs "$Label.logcat.log"
    $logcatProcess = $null
    if ($appPid) {
        $logcatProcess = Start-Process $adb -ArgumentList @('-s', $Device, 'logcat', '-v', 'brief', "--pid=$appPid") `
            -PassThru -WindowStyle Hidden -RedirectStandardOutput "$logcat.raw"
    } else {
        Write-Host 'The app did not start; see the logcat excerpt.'
    }

    # ---- 4. wait for the app to finish ----
    $watch = [Diagnostics.Stopwatch]::StartNew()
    $done = $null
    while ($watch.Elapsed.TotalSeconds -lt $TimeoutSeconds) {
        Start-Sleep -Seconds 5
        # The app reports to logcat as well, so the end is seen even when it
        # cannot reach the fixture server.
        $done = & $adb -s $Device logcat -d -v brief -s flutter 2>$null |
            Select-String -Pattern 'VN_RELEASE_CHECK DONE pass=(\d+) fail=(\d+)' | Select-Object -Last 1
        if ($done) { break }
        if (-not (& $adb -s $Device shell pidof $ApplicationId | Out-String).Trim()) {
            Write-Host 'The app process is gone.'
            break
        }
    }

    # ---- 5. logcat: load failures and crashes of the app's own process ----
    $problemPattern = 'dlopen failed|not 16KB aligned|FATAL EXCEPTION|UnsatisfiedLinkError|ClassNotFoundException|NoSuchMethodError|NoClassDefFoundError'
    if ($logcatProcess) {
        Start-Sleep -Seconds 1
        Stop-Process -Id $logcatProcess.Id -Force -ErrorAction SilentlyContinue
        Get-Content "$logcat.raw" |
            Select-String -Pattern "VN_RELEASE_CHECK|$problemPattern|page size|AndroidRuntime" |
            ForEach-Object { $_.Line } | Set-Content -Encoding utf8 $logcat
        Remove-Item "$logcat.raw" -Force -ErrorAction SilentlyContinue
    } else {
        # The process never appeared: keep whatever the system said about it.
        & $adb -s $Device logcat -d -v brief 2>&1 |
            Select-String -SimpleMatch -Pattern $ApplicationId, 'AndroidRuntime', 'not 16KB aligned' |
            ForEach-Object { $_.Line } | Set-Content -Encoding utf8 $logcat
    }
    $problems = @(Select-String -Path $logcat -Pattern $problemPattern)
    & $adb -s $Device shell am force-stop $ApplicationId | Out-Null

    # ---- 6. ffprobe validation on the host ----
    $validateExit = 1
    if (Test-Path (Join-Path $outputs 'manifest.json')) {
        python (Join-Path $PSScriptRoot 'validate_output.py') $outputs --report (Join-Path $logs "$Label.ffprobe_report.json") 2>&1 |
            Tee-Object -FilePath (Join-Path $logs "$Label.ffprobe.log") | Select-Object -Last 12
        $validateExit = $LASTEXITCODE
    } else {
        Write-Host "No manifest in $outputs; the app did not finish."
    }
    foreach ($file in 'device.log', 'capabilities.json', 'manifest.json') {
        $source = Join-Path $outputs $file
        if (Test-Path $source) { Copy-Item $source (Join-Path $logs "$Label.$file") -Force }
    }

    $passed = if ($done) { [int]$done.Matches[0].Groups[1].Value } else { 0 }
    $failed = if ($done) { [int]$done.Matches[0].Groups[2].Value } else { -1 }
    $summary = @(
        "project:            $Project",
        "device:             $Device, Android $release (API $sdkLevel), $abi",
        "page size:          $pageSize bytes",
        "apk:                $([math]::Round((Get-Item $apk).Length / 1MB, 1)) MB, 16 KB static check exit $alignmentExit",
        "release check:      $(if ($done) { "$passed steps passed, $failed failed" } else { 'did not finish' }) in $([int]$watch.Elapsed.TotalSeconds) s",
        "logcat problems:    $($problems.Count) (load failures or crashes in the app's process, pid $appPid)",
        "ffprobe validation: exit $validateExit"
    )
    $summary | Tee-Object -FilePath (Join-Path $logs "$Label.summary.txt")
    if (-not $done -or $failed -ne 0 -or $problems.Count -ne 0 -or $validateExit -ne 0 -or $alignmentExit -ne 0) { exit 1 }
    exit 0
} finally {
    if ($server) { Stop-Process -Id $server.Id -Force -ErrorAction SilentlyContinue }
}
