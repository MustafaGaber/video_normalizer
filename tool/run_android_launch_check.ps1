<#
.SYNOPSIS
  Installs an APK of the example app on a device, starts it, and records
  whether it comes up: process alive, activity resumed, no load failure or
  crash in its log, and a screenshot.

.DESCRIPTION
  This is the smallest possible run-time check of the ordinary example app
  (lib/main.dart, no test hooks). It is what "does the release build start on
  a 16 KB device?" needs; tool/run_android_release_check.ps1 goes further and
  normalizes videos.

.EXAMPLE
  .\tool\run_android_launch_check.ps1 -Device emulator-5556 -Label example-16k
#>
param(
    [string]$Device = 'emulator-5554',
    [string]$Apk = 'packages/video_normalizer/example/build/app/outputs/flutter-apk/app-release.apk',
    [string]$Label = 'example-launch',
    [string]$LogDirectory = 'docs/logs/M1',
    [string]$ApplicationId = 'com.kidgenix.video_normalizer_example',
    [int]$SettleSeconds = 10
)

$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
$logs = Join-Path $root $LogDirectory
New-Item -ItemType Directory -Force $logs | Out-Null
$apkPath = Join-Path $root $Apk
if (-not (Test-Path $apkPath)) { Write-Error "No APK at $apkPath" }

$adb = (Get-Command adb -ErrorAction SilentlyContinue).Source
if (-not $adb) {
    $sdk = if ($env:ANDROID_HOME) { $env:ANDROID_HOME } else { Join-Path $env:LOCALAPPDATA 'Android\Sdk' }
    $adb = Join-Path $sdk 'platform-tools\adb.exe'
}
if (-not ((& $adb devices) -match "^$Device\s+device")) {
    Write-Error "Device $Device is not connected."
}

$sdkLevel = (& $adb -s $Device shell getprop ro.build.version.sdk | Out-String).Trim()
$release = (& $adb -s $Device shell getprop ro.build.version.release | Out-String).Trim()
$pageSize = (& $adb -s $Device shell getconf PAGE_SIZE | Out-String).Trim()

& $adb -s $Device shell am force-stop $ApplicationId | Out-Null
& $adb -s $Device uninstall $ApplicationId 2>$null | Out-Null
$install = (& $adb -s $Device install -r $apkPath 2>&1 | Out-String).Trim()
if ($install -notmatch 'Success') { Write-Error "adb install failed: $install" }
& $adb -s $Device logcat -c
$start = (& $adb -s $Device shell am start -W -n "$ApplicationId/.MainActivity" | Out-String)
Start-Sleep -Seconds $SettleSeconds

$appPid = (& $adb -s $Device shell pidof $ApplicationId | Out-String).Trim()
$resumed = (& $adb -s $Device shell dumpsys activity activities | Select-String -Pattern 'ResumedActivity' | Select-Object -First 2 | ForEach-Object { $_.Line.Trim() }) -join ' | '
$problemPattern = 'dlopen failed|not 16KB aligned|FATAL EXCEPTION|UnsatisfiedLinkError|ClassNotFoundException|NoSuchMethodError|NoClassDefFoundError'
$log = if ($appPid) { & $adb -s $Device logcat -d -v brief "--pid=$appPid" 2>&1 } else { & $adb -s $Device logcat -d -v brief 2>&1 | Select-String -SimpleMatch $ApplicationId | ForEach-Object { $_.Line } }
$problems = @($log | Select-String -Pattern $problemPattern)

# A screenshot, taken on the device and pulled as a file so that no shell
# layer can alter the binary data.
$remote = '/sdcard/vn_launch_check.png'
$screenshot = Join-Path $logs "$Label.png"
& $adb -s $Device shell screencap -p $remote | Out-Null
# adb reports the transfer on stderr; through cmd it cannot be mistaken for an error.
cmd /c "`"$adb`" -s $Device pull $remote `"$screenshot`" 2>&1" | Out-Null
& $adb -s $Device shell rm $remote | Out-Null
& $adb -s $Device shell am force-stop $ApplicationId | Out-Null

$launchState = if ($start -match 'Status:\s*(\S+)') { $Matches[1] } else { '?' }
$totalTime = if ($start -match 'TotalTime:\s*(\d+)') { $Matches[1] } else { '?' }
$ok = ($launchState -eq 'ok') -and $appPid -and ($resumed -match [regex]::Escape($ApplicationId)) -and ($problems.Count -eq 0)
@(
    "apk:              $Apk ($([math]::Round((Get-Item $apkPath).Length / 1MB, 1)) MB)",
    "device:           $Device, Android $release (API $sdkLevel)",
    "page size:        $pageSize bytes",
    "am start -W:      status $launchState, total time $totalTime ms",
    "process:          $(if ($appPid) { "alive after $SettleSeconds s, pid $appPid" } else { 'NOT running' })",
    "resumed activity: $resumed",
    "logcat problems:  $($problems.Count) (load failures or crashes in the app's process)",
    "screenshot:       $LogDirectory/$Label.png",
    "result:           $(if ($ok) { 'PASS' } else { 'FAIL' })"
) | Tee-Object -FilePath (Join-Path $logs "$Label.summary.txt")
if ($problems.Count -gt 0) { $problems | ForEach-Object { $_.Line } | Select-Object -First 20 }
if (-not $ok) { exit 1 }
exit 0
