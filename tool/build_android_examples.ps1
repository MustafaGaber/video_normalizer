<#
.SYNOPSIS
  Builds the release APK and AAB of every Android consumer configuration and
  checks each artifact for 16 KB page-size compatibility.

.DESCRIPTION
  Consumer configurations (see docs/ANDROID_BUILD.md):

    agp9             packages/video_normalizer/example   AGP 9.x, built-in Kotlin, no Kotlin Gradle Plugin
    agp9_kotlin_off  packages/video_normalizer/example   the same project with -Pandroid.builtInKotlin=false:
                                                         Flutter's Gradle plugin then applies its own KGP
    agp9_kgp         example_agp9_kgp                    the unmodified Flutter template: AGP 9.x + KGP
    agp8             example_agp8                        AGP 8.x + KGP (expected to fail with Flutter 3.50)

  agp9 is built last by default, so that the artifacts left in the canonical
  example's build directory are those of its real configuration.

  A passing build of one configuration is not evidence for another, so each is
  built on its own. Logs and the 16 KB reports go to -LogDirectory.

  On Windows, when the project and the pub cache are on different drives,
  Kotlin's incremental compiler fails in plugins that live in the pub cache
  (docs/TROUBLESHOOTING.md). The script then passes
  -Pkotlin.incremental=false to Gradle, so that the unmodified template in
  example_agp9_kgp can be built without editing its gradle.properties. The
  exact command of every build is the first line of its log.

.EXAMPLE
  .\tool\build_android_examples.ps1
  .\tool\build_android_examples.ps1 -Configurations agp9
  .\tool\build_android_examples.ps1 -Configurations agp8      # reproduces the Flutter 3.50 failure
#>
param(
    [string[]]$Configurations = @('agp9_kotlin_off', 'agp9_kgp', 'agp9'),
    [string]$LogDirectory = 'docs/logs/M1'
)

$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
$logs = Join-Path $root $LogDirectory
New-Item -ItemType Directory -Force $logs | Out-Null

# Build tools format numbers with the default locale; pin it so that a
# regional format with non-ASCII digits cannot break the Kotlin daemon.
if (-not $env:JAVA_TOOL_OPTIONS) { $env:JAVA_TOOL_OPTIONS = '-Duser.language=en -Duser.country=US' }

# Kotlin's incremental caches cannot span two Windows drives.
$pubCache = if ($env:PUB_CACHE) { $env:PUB_CACHE } else { Join-Path $env:LOCALAPPDATA 'Pub\Cache' }
$crossDrive = [IO.Path]::GetPathRoot($pubCache) -ne [IO.Path]::GetPathRoot($root)
$incrementalArgument = if ($crossDrive) { '--android-project-arg=kotlin.incremental=false' } else { '' }
if ($crossDrive) {
    Write-Host "The pub cache ($pubCache) and the project ($root) are on different drives: building with -Pkotlin.incremental=false."
}

$projects = @{
    'agp9'            = @{ Path = 'packages/video_normalizer/example'; Extra = ''; Note = '' }
    'agp9_kotlin_off' = @{
        Path  = 'packages/video_normalizer/example'
        Extra = '--android-project-arg=android.builtInKotlin=false --android-project-arg=android.newDsl=false'
        Note  = ' overridden with -Pandroid.builtInKotlin=false -Pandroid.newDsl=false (KGP applied by Flutter)'
    }
    'agp9_kgp'        = @{ Path = 'example_agp9_kgp'; Extra = ''; Note = '' }
    'agp8'            = @{ Path = 'example_agp8'; Extra = '--android-skip-build-dependency-validation'; Note = '' }
}

function Get-GradleVersions([string]$androidDirectory) {
    $settings = Get-Content (Join-Path $androidDirectory 'settings.gradle.kts') -Raw
    $wrapper = Get-Content (Join-Path $androidDirectory 'gradle/wrapper/gradle-wrapper.properties') -Raw
    $properties = Get-Content (Join-Path $androidDirectory 'gradle.properties') -Raw
    $agp = if ($settings -match 'com\.android\.application"\)\s+version\s+"([^"]+)"') { $Matches[1] } else { '?' }
    $kgp = if ($settings -match 'org\.jetbrains\.kotlin\.android"\)\s+version\s+"([^"]+)"') { $Matches[1] } else { 'not declared' }
    $gradle = if ($wrapper -match 'gradle-([0-9.]+)-(?:bin|all)\.zip') { $Matches[1] } else { '?' }
    $builtIn = if ($properties -match '(?m)^\s*android\.builtInKotlin\s*=\s*(\S+)') { $Matches[1] } else { 'unset' }
    "AGP $agp, Gradle $gradle, KGP $kgp, android.builtInKotlin=$builtIn"
}

$results = @()
foreach ($configuration in $Configurations) {
    $project = $projects[$configuration]
    if (-not $project) { Write-Error "Unknown configuration '$configuration'. Known: $($projects.Keys -join ', ')" }
    $directory = Join-Path $root $project.Path
    $versions = (Get-GradleVersions (Join-Path $directory 'android')) + $project.Note
    Write-Host "`n=== $configuration ($versions) ==="

    $artifacts = @()
    foreach ($kind in 'apk', 'appbundle') {
        $log = Join-Path $logs "build_${configuration}_${kind}_release.log"
        $watch = [Diagnostics.Stopwatch]::StartNew()
        Push-Location $directory
        try {
            $command = "flutter build $kind --release $($project.Extra) $incrementalArgument".Trim() -replace '\s+', ' '
            "`$ $command   (in $($project.Path))" | Set-Content -Encoding utf8 $log
            cmd /c "$command 2>&1" | Tee-Object -FilePath $log -Append | Select-Object -Last 4
            $exit = $LASTEXITCODE
        } finally {
            Pop-Location
        }
        $artifact = if ($kind -eq 'apk') {
            Join-Path $directory 'build/app/outputs/flutter-apk/app-release.apk'
        } else {
            Join-Path $directory 'build/app/outputs/bundle/release/app-release.aab'
        }
        $ok = ($exit -eq 0) -and (Test-Path $artifact)
        if ($ok) { $artifacts += $artifact }
        $results += [pscustomobject]@{
            Configuration = $configuration
            Versions      = $versions
            Artifact      = $kind
            Result        = if ($ok) { 'PASS' } else { 'FAIL' }
            Seconds       = [int]$watch.Elapsed.TotalSeconds
            SizeMB        = if ($ok) { [math]::Round((Get-Item $artifact).Length / 1MB, 1) } else { $null }
        }
    }

    if ($artifacts.Count -gt 0) {
        $report = Join-Path $logs "check_16kb_${configuration}.log"
        python (Join-Path $PSScriptRoot 'check_16kb.py') @artifacts --json (Join-Path $logs "check_16kb_${configuration}.json") 2>&1 |
            Tee-Object -FilePath $report | Select-Object -Last 3
        $results += [pscustomobject]@{
            Configuration = $configuration
            Versions      = $versions
            Artifact      = '16 KB check'
            Result        = if ($LASTEXITCODE -eq 0) { 'PASS' } else { 'FAIL' }
            Seconds       = $null
            SizeMB        = $null
        }
    }
}

Write-Host ''
$lines = @("Flutter: $((cmd /c 'flutter --version 2>&1' | Select-Object -First 1))", '')
foreach ($configuration in ($results | Select-Object -ExpandProperty Configuration -Unique)) {
    $rows = @($results | Where-Object { $_.Configuration -eq $configuration })
    $lines += "$configuration  ($($rows[0].Versions))"
    foreach ($row in $rows) {
        $time = if ($null -ne $row.Seconds) { "$($row.Seconds) s" } else { '' }
        $size = if ($null -ne $row.SizeMB) { "$($row.SizeMB) MB" } else { '' }
        $lines += ('    {0,-12} {1,-5} {2,7} {3,9}' -f $row.Artifact, $row.Result, $time, $size)
    }
    $lines += ''
}
$lines | Tee-Object -FilePath (Join-Path $logs 'build_matrix.txt')
if ($results | Where-Object { $_.Result -eq 'FAIL' }) { exit 1 }
exit 0
