param([string]$OutputDirectory)
$ErrorActionPreference = 'Stop'
& python -B (Join-Path $PSScriptRoot 'wpf-tests.py') picker $OutputDirectory
if ($LASTEXITCODE) {throw 'WPF picker test failed.'}
