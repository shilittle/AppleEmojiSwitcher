param([string]$OutputDirectory = (Join-Path $PSScriptRoot '..\.build\picker\visual'))
Set-StrictMode -Version 2.0
$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.Drawing
$root = Split-Path -Parent $PSScriptRoot
$assembly = [Reflection.Assembly]::Load([IO.File]::ReadAllBytes((Join-Path $root 'bin\PanelController.exe')))
$catalogType = $assembly.GetType('AesPicker.Catalog', $true)
$formType = $assembly.GetType('AesPicker.PickerForm', $true)
$flags = [Reflection.BindingFlags]'Instance,NonPublic'
$catalog = $catalogType.GetMethod('Load').Invoke($null, @('unused-embedded-path'))
[IO.Directory]::CreateDirectory([IO.Path]::GetFullPath($OutputDirectory)) | Out-Null
$oldMode = $env:AES_PICKER_TEST_MODE
$oldRegistry = $env:AES_PICKER_TEST_REGISTRY_PATH
$env:AES_PICKER_TEST_MODE = '1'
$env:AES_PICKER_TEST_REGISTRY_PATH = 'Software\AppleEmojiSwitcher\Tests\Visual-' + [Guid]::NewGuid().ToString('N')
try {
    [Windows.Forms.Application]::EnableVisualStyles()
    foreach ($scenario in @('default', 'minimum', 'empty', '125', '150', '200')) {
        $form = [Activator]::CreateInstance($formType, $flags, $null, @($catalog, 'unused-embedded-path', $null), $null)
        try {
            $form.Icon = [Drawing.Icon]::ExtractAssociatedIcon((Join-Path $root 'bin\PanelController.exe'))
            $formType.GetField('_tray', $flags).GetValue($form).Visible = $false
            $form.StartPosition = 'Manual'
            $form.Location = New-Object Drawing.Point(-24000, -24000)
            $form.Show()
            if ($scenario -eq 'minimum') { $form.Size = $form.MinimumSize }
            if ($scenario -eq 'empty') { $formType.GetField('_search', $flags).GetValue($form).Text = 'no-such-emoji-xyz' }
            if ($scenario -match '^\d+$') {
                $scale = [single]$scenario / 100
                $fontSizes = New-Object 'System.Collections.Generic.List[object]'
                function Save-ControlFont($control) {
                    $fontSizes.Add(@($control, $control.Font))
                    foreach ($child in $control.Controls) { Save-ControlFont $child }
                }
                Save-ControlFont $form
                $form.AutoScaleMode = 'None'
                $form.Scale((New-Object Drawing.SizeF($scale, $scale)))
                foreach ($item in $fontSizes) {
                    $item[0].Font = New-Object Drawing.Font($item[1].FontFamily, ($item[1].Size * $scale), $item[1].Style)
                }
            }
            $form.PerformLayout()
            [Windows.Forms.Application]::DoEvents()
            foreach ($field in @('_copy', '_native', '_previousPage', '_nextPage', '_details')) {
                $control = $formType.GetField($field, $flags).GetValue($form)
                $bounds = $form.RectangleToClient($control.RectangleToScreen($control.ClientRectangle))
                if (-not $form.ClientRectangle.Contains($bounds)) { throw ('Clipped control in ' + $scenario + ': ' + $field) }
            }
            $bitmap = New-Object Drawing.Bitmap($form.Width, $form.Height)
            try {
                $form.DrawToBitmap($bitmap, (New-Object Drawing.Rectangle(0, 0, $form.Width, $form.Height)))
                $path = Join-Path $OutputDirectory ('panel-' + $scenario + '.png')
                $bitmap.Save($path, [Drawing.Imaging.ImageFormat]::Png)
                [IO.Path]::GetFullPath($path)
            }
            finally { $bitmap.Dispose() }
        }
        finally { $form.Dispose() }
    }
}
finally {
    $env:AES_PICKER_TEST_MODE = $oldMode
    $env:AES_PICKER_TEST_REGISTRY_PATH = $oldRegistry
}
