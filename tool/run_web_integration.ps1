<#
.SYNOPSIS
  Runs the integration tests in Chrome and validates every output with ffprobe.

.DESCRIPTION
  1. starts tool/fixture_server.py unless one already answers on -Port;
  2. starts chromedriver unless one already listens on port 4444;
  3. runs `flutter drive -d chrome` with integration_test/<Target>;
  4. runs tool/validate_output.py on what the tests uploaded.

  While the tests run, the memory of the Chrome processes that chromedriver
  started is sampled every two seconds into <name>.chrome-memory.csv: the sum
  of their working sets and the largest single process. Decoded video frames
  live outside the JavaScript heap, so a frame leak shows up here and not in
  performance.memory.

  Chrome runs headless, as `flutter drive` does by default. -Headed shows the
  window; that mode was not used for the recorded results.

  Fixtures must exist (tool/make_fixtures.ps1). chromedriver must match the
  installed Chrome; see docs/WEB_BROWSERS.md.

.EXAMPLE
  .\tool\run_web_integration.ps1 -ChromeDriver .tools\chromedriver\chromedriver-win64\chromedriver.exe
  .\tool\run_web_integration.ps1 -Target smoke_test.dart -Manifest smoke_manifest.json
  .\tool\run_web_integration.ps1 -Target web_test.dart -Manifest web_manifest.json
  .\tool\run_web_integration.ps1 -Target hdr_test.dart -Manifest hdr_manifest.json
  .\tool\run_web_integration.ps1 -Mode release
#>
param(
    [string]$Target = 'normalize_test.dart',
    [string]$Manifest = 'manifest.json',
    [int]$Port = 8765,
    [string]$LogDirectory = 'docs/logs/M3',
    [string]$Label = 'web',
    [string]$ChromeDriver = 'chromedriver',
    [ValidateSet('debug', 'profile', 'release')][string]$Mode = 'debug',
    [switch]$Headed
)

$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
$example = Join-Path $root 'packages/video_normalizer/example'
$outputs = Join-Path $root "test_outputs/$Label"
$logs = Join-Path $root $LogDirectory
$name = [IO.Path]::GetFileNameWithoutExtension($Target)
if ($Mode -ne 'debug') { $name = "$name-$Mode" }
New-Item -ItemType Directory -Force $outputs, $logs | Out-Null
$env:JAVA_TOOL_OPTIONS = ''

function Test-Port([int]$number) {
    $client = New-Object Net.Sockets.TcpClient
    try { $client.Connect('127.0.0.1', $number); return $true } catch { return $false } finally { $client.Close() }
}

$started = @()
try {
    if (-not (Test-Port $Port)) {
        $started += Start-Process python -ArgumentList @((Join-Path $root 'tool/fixture_server.py'), '--port', $Port) -PassThru -WindowStyle Hidden
        Start-Sleep -Seconds 2
    }
    if (-not (Test-Port 4444)) {
        $started += Start-Process $ChromeDriver -ArgumentList '--port=4444' -PassThru -WindowStyle Hidden
        Start-Sleep -Seconds 2
    }
    if (-not (Test-Port 4444)) { throw 'chromedriver does not listen on port 4444.' }

    $deviceLog = Join-Path $outputs 'device.log'
    $deviceLogOffset = if (Test-Path $deviceLog) { (Get-Item $deviceLog).Length } else { 0 }

    # ---- memory of the Chrome processes under test ----
    $memoryCsv = Join-Path $logs "$name.chrome-memory.csv"
    $sampler = Start-Job -ArgumentList $memoryCsv -ScriptBlock {
        param($csv)
        'time,processes,total_working_set_mb,largest_process_mb' | Out-File $csv -Encoding utf8
        while ($true) {
            $all = Get-CimInstance Win32_Process -Filter "Name='chrome.exe'" |
                Where-Object { $_.CommandLine -match 'scoped_dir' }
            if ($all) {
                $total = [int](($all | Measure-Object WorkingSetSize -Sum).Sum / 1MB)
                $largest = [int](($all | Measure-Object WorkingSetSize -Maximum).Maximum / 1MB)
                "$(Get-Date -Format HH:mm:ss),$(@($all).Count),$total,$largest" | Out-File $csv -Append -Encoding utf8
            }
            Start-Sleep -Seconds 2
        }
    }

    # ---- the tests ----
    $arguments = @(
        'drive', '-d', 'chrome', "--$Mode",
        '--driver=test_driver/integration_test.dart',
        "--target=integration_test/$Target",
        "--dart-define=OUTPUT_LABEL=$Label"
    )
    if ($Mode -eq 'debug') { $arguments = $arguments | Where-Object { $_ -ne '--debug' } }
    $arguments += $(if ($Headed) { '--no-headless' } else { '--headless' })
    $driveLog = Join-Path $outputs "$name.drive.log"
    "flutter $($arguments -join ' ')" | Out-File $driveLog -Encoding utf8
    Push-Location $example
    try {
        cmd /c "flutter $($arguments -join ' ') >> `"$driveLog`" 2>&1"
        $driveExit = $LASTEXITCODE
    } finally {
        Pop-Location
        Stop-Job $sampler -ErrorAction SilentlyContinue
        Remove-Job $sampler -Force -ErrorAction SilentlyContinue
    }

    # ---- trimmed logs ----
    $kept = Get-Content $driveLog | Where-Object {
        $_ -notmatch '^\s*(dart-sdk/|packages/|dart:|lib/_engine|org-dartlang)' -and $_ -match '\S'
    }
    $kept | Out-File (Join-Path $logs "$name.drive.txt") -Encoding utf8
    if (Test-Path $deviceLog) {
        $stream = [IO.File]::OpenRead($deviceLog)
        try {
            $null = $stream.Seek($deviceLogOffset, 'Begin')
            $reader = New-Object IO.StreamReader($stream, [Text.Encoding]::UTF8)
            $reader.ReadToEnd() | Out-File (Join-Path $logs "$name.device.txt") -Encoding utf8
        } finally { $stream.Close() }
    }
    $memory = Import-Csv $memoryCsv
    if ($memory) {
        $totals = $memory | ForEach-Object { [int]$_.total_working_set_mb } | Sort-Object
        $largest = $memory | ForEach-Object { [int]$_.largest_process_mb } | Sort-Object
        "Chrome memory, $($memory.Count) samples: total working set median $($totals[[int]($totals.Count / 2)]) MB, " +
            "peak $($totals[-1]) MB; largest single process peak $($largest[-1]) MB" |
            Tee-Object (Join-Path $logs "$name.chrome-memory.txt")
    }

    # ---- ffprobe on the host ----
    $validation = Join-Path $logs "$name.validation.txt"
    cmd /c "python `"$(Join-Path $root 'tool/validate_output.py')`" `"$outputs`" --manifest $Manifest > `"$validation`" 2>&1"
    $validateExit = $LASTEXITCODE
    Get-Content $validation | Select-Object -Last 4

    "flutter drive exit code: $driveExit; validation exit code: $validateExit"
    if ($driveExit -ne 0 -or $validateExit -ne 0) { exit 1 }
} finally {
    foreach ($process in $started) {
        Stop-Process -Id $process.Id -Force -ErrorAction SilentlyContinue
    }
}
