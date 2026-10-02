Set-StrictMode -Version 2.0
$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
$library = Join-Path ([IO.Path]::GetTempPath()) ('PickerUiTests-' + [Guid]::NewGuid().ToString('N') + '.dll')
$compiler = Join-Path $env:SystemRoot 'Microsoft.NET\Framework64\v4.0.30319\csc.exe'
$source = Join-Path $root 'native\picker\*.cs'
& $compiler /nologo /target:library /langversion:5 /r:System.Core.dll /r:System.Windows.Forms.dll /r:System.Drawing.dll /r:System.IO.Compression.dll ("/out:" + $library) $source (Join-Path $PSScriptRoot 'PickerUiTests.cs')
if ($LASTEXITCODE -ne 0) { throw 'Picker UI test build failed' }
[Reflection.Assembly]::Load([IO.File]::ReadAllBytes($library)) | Out-Null
try { [AesPicker.Tests.PickerUiTests]::RunAll() }
finally { [IO.File]::Delete($library) }
'PASS picker UI: exact UTF-16, search/categories/recents, form construction, minimum layout, arrow navigation, search editing, keyboard pagination, and rebuilt tiles at 125/150/200 percent scale.'
