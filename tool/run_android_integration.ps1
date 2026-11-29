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

  While the tests run, the app's memory (`dumpsys meminfo`) is sampled every
  five seconds into <name>.meminfo.csv: a whole video held in memory, or
  memory that grows from one job to the next, shows up there.

  Fixtures must exist (tool/make_fixtures.ps1). Logs go to -LogDirectory.

  -Project runs the same tests inside another consumer project (for example
  example_agp9_kgp, whose android/ directory is the unmodified Flutter
  template), and -Label keeps that run's outputs and logs apart.

.EXAMPLE
  .\tool\run_android_integration.ps1
  .\tool\run_android_integration.ps1 -Target smoke_test.dart -Manifest smoke_manifest.json
  .\tool\run_android_integration.ps1 -Target hdr_test.dart -Manifest hdr_manifest.json
  .\tool\run_android_integration.ps1 -Project example_agp9_kgp -Label android-kgp -Target smoke_test.dart -Manifest smoke_manifest.json
  # A physical device reaches the fixture server through a reverse port forward:
  adb reverse tcp:8765 tcp:8765
  .\tool\run_android_integration.ps1 -Device <serial> -Label android-phone -FixtureServer http://127.0.0.1:8765
#>
param(
    [string]$Device = 'emulator-5554',
    [string]$Target = 'normalize_test.dart',
    [string]$Manifest = 'manifest.json',
    [int]$Port = 8765,
    [string]$FixtureServer = '',
    [string]$LogDirectory = 'docs/logs/M1',
    [string]$Project = 'packages/video_normalizer/example',
    [string]$Label = 'android',
    [string]$ApplicationId = ''
)

$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
$canonical = Join-Path $root 'packages/video_normalizer/example'
$example = Join-Path $root $Project
$outputs = Join-Path $root "test_outputs/$Label"
$logs = Join-Path $root $LogDirectory
New-Item -ItemType Directory -Force $logs | Out-Null
$name = [IO.Path]::GetFileNameWithoutExtension($Target)
if ($Label -ne 'android') { $name = "$Label.$name" }

if (-not $ApplicationId) {
    $gradle = Get-Content (Join-Path $example 'android/app/build.gradle.kts') -Raw
    if ($gradle -match 'applicationId\s*=\s*"([^"]+)"') { $ApplicationId = $Matches[1] }
    else { Write-Error "No applicationId found in $Project/android/app/build.gradle.kts; pass -ApplicationId." }
}

# The tests and their driver live in the canonical example; another project
# reaches them through a relative path.
Push-Location $example
try {
    $driverPath = (Resolve-Path -Relative (Join-Path $canonical 'test_driver/integration_test.dart')) -replace '\\', '/'
    $targetPath = (Resolve-Path -Relative (Join-Path $canonical "integration_test/$Target")) -replace '\\', '/'
} finally {
    Pop-Location
}

# On Windows, Kotlin's incremental compiler fails in pub-cache plugins when
# the project is on another drive (docs/TROUBLESHOOTING.md). The canonical
# example switches it off in gradle.properties; for any other project the
# same is passed on the command line, so its files stay untouched.
$pubCache = if ($env:PUB_CACHE) { $env:PUB_CACHE } else { Join-Path $env:LOCALAPPDATA 'Pub\Cache' }
$extraArguments = ''
if ([IO.Path]::GetPathRoot($pubCache) -ne [IO.Path]::GetPathRoot($root)) {
    $extraArguments = '--android-project-arg=kotlin.incremental=false'
}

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
    # The device log on the host is appended to by every run; remember where
    # this run starts.
    $deviceLog = Join-Path $outputs 'device.log'
    $deviceLogOffset = if (Test-Path $deviceLog) { (Get-Content $deviceLog).Count } else { 0 }
    New-Item -ItemType Directory -Force $outputs | Out-Null
    $rawLog = Join-Path $outputs "$name.drive.raw.log"

    # Memory sampler: total PSS and its largest parts, every five seconds.
    $memoryLog = Join-Path $logs "$name.meminfo.csv"
    'time,total_pss_kb,java_heap_kb,native_heap_kb,graphics_kb' | Set-Content -Encoding ascii $memoryLog
    $sampler = Start-Job -ArgumentList $adb, $Device, $ApplicationId, $memoryLog -ScriptBlock {
        param($adb, $device, $package, $path)
        while ($true) {
            $dump = (& $adb -s $device shell dumpsys meminfo $package 2>$null | Out-String)
            if ($dump -match 'TOTAL PSS:\s+(\d+)') {
                $total = $Matches[1]
                $java = if ($dump -match 'Java Heap:\s+(\d+)') { $Matches[1] } else { '' }
                $native = if ($dump -match 'Native Heap:\s+(\d+)') { $Matches[1] } else { '' }
                $graphics = if ($dump -match 'Graphics:\s+(\d+)') { $Matches[1] } else { '' }
                "$(Get-Date -Format 'HH:mm:ss'),$total,$java,$native,$graphics" | Add-Content -Encoding ascii $path
            }
            Start-Sleep -Seconds 5
        }
    }

    Push-Location $example
    try {
        $serverDefine = if ($FixtureServer) { "--dart-define=FIXTURE_SERVER=$FixtureServer" } else { '' }
        $command = ("flutter drive --driver=$driverPath --target=$targetPath -d $Device --keep-app-running --dart-define=OUTPUT_LABEL=$Label $serverDefine $extraArguments".Trim()) -replace '\s+', ' '
        "`$ $command   (in $Project)" | Set-Content -Encoding utf8 $rawLog
        cmd /c "$command 2>&1" | Tee-Object -FilePath $rawLog -Append
        $driveExit = $LASTEXITCODE
    } finally {
        Pop-Location
        Stop-Job $sampler -ErrorAction SilentlyContinue
        Remove-Job $sampler -Force -ErrorAction SilentlyContinue
    }
    $samples = @(Import-Csv $memoryLog | Where-Object { $_.total_pss_kb })
    if ($samples.Count -gt 0) {
        $pss = $samples | ForEach-Object { [int]$_.total_pss_kb }
        $peak = ($pss | Measure-Object -Maximum).Maximum
        $median = ($pss | Sort-Object)[[int]($pss.Count / 2)]
        Write-Host "Memory: $($samples.Count) samples, total PSS median $([int]($median / 1024)) MB, peak $([int]($peak / 1024)) MB."
    }
    # Keep the tool's own output and the test runner's lines; drop the
    # device's codec chatter (about a megabyte per run). The raw log stays in
    # test_outputs/, which is not committed.
    Get-Content $rawLog | Where-Object { $_ -notmatch '^[VDIWEF]/' -or $_ -match '^I/flutter' } |
        Set-Content -Encoding utf8 (Join-Path $logs "$name.drive.log")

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
        python (Join-Path $PSScriptRoot 'validate_output.py') $outputs --manifest $Manifest --report (Join-Path $logs "$name.ffprobe_report.json") 2>&1 |
            Tee-Object -FilePath (Join-Path $logs "$name.ffprobe.log")
        $validateExit = $LASTEXITCODE
    } else {
        Write-Host "No manifest at $manifestPath; the tests did not finish."
    }
    foreach ($file in 'capabilities.json', $Manifest) {
        $source = Join-Path $outputs $file
        if (Test-Path $source) { Copy-Item $source (Join-Path $logs "$name.$file") -Force }
    }
    if (Test-Path $deviceLog) {
        Get-Content $deviceLog | Select-Object -Skip $deviceLogOffset |
            Set-Content -Encoding utf8 (Join-Path $logs "$name.device.log")
    }

    Write-Host ''
    Write-Host "flutter drive exit: $driveExit   ffprobe validation exit: $validateExit   codecs held: $($held.Count)"
    if ($driveExit -ne 0 -or $validateExit -ne 0 -or $held.Count -ne 0) { exit 1 }
    exit 0
} finally {
    if ($server) { Stop-Process -Id $server.Id -Force -ErrorAction SilentlyContinue }
}
