<#
.SYNOPSIS
  Generates the test fixtures with ffmpeg (Windows entry point).

.DESCRIPTION
  A thin wrapper around tool/make_fixtures.py, which holds the single
  definition of every fixture so that this script and make_fixtures.sh cannot
  drift apart. Fixtures are written to ./fixtures and are not committed.

  ffmpeg is a development tool here: it creates test inputs. It is never a
  dependency of the package.

.EXAMPLE
  .\tool\make_fixtures.ps1
  .\tool\make_fixtures.ps1 --priority P0
  .\tool\make_fixtures.ps1 --only h264_vfr.mp4
  .\tool\make_fixtures.ps1 --large
  .\tool\make_fixtures.ps1 --list
#>
$ErrorActionPreference = 'Stop'

$python = Get-Command python -ErrorAction SilentlyContinue
if (-not $python) { $python = Get-Command py -ErrorAction SilentlyContinue }
if (-not $python) {
    Write-Error 'Python 3 was not found on PATH. Install it with: winget install Python.Python.3.12'
    exit 1
}
if (-not (Get-Command ffmpeg -ErrorAction SilentlyContinue)) {
    Write-Error 'ffmpeg was not found on PATH. Install it with: winget install Gyan.FFmpeg'
    exit 1
}

$script = Join-Path $PSScriptRoot 'make_fixtures.py'
& $python.Source $script @args
exit $LASTEXITCODE
