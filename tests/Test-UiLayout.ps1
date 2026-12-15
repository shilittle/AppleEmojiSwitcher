param([string]$OutputDirectory)
$ErrorActionPreference = 'Stop'
& python -B (Join-Path $PSScriptRoot 'wpf-tests.py') desktop $OutputDirectory
if ($LASTEXITCODE) {throw 'WPF desktop test failed.'}
