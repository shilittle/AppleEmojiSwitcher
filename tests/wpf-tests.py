"""Exercise real WPF views without attaching a hotkey or executing a font transaction."""
from pathlib import Path
import os
import subprocess
import sys
import tempfile

root = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(root / 'scripts'))
from wpf_build import wpf_inputs

compiler = Path(os.environ['SystemRoot']) / 'Microsoft.NET/Framework64/v4.0.30319/csc.exe'
views = root / 'native/views'
shared, options, markup = wpf_inputs(root, compiler, 'Picker')
sources = [*shared, *[p for p in (root / 'native/picker').glob('*.cs') if p.name not in ('Program.cs', 'AssemblyInfo.cs')],
           *[p for p in (root / 'native/desktop').glob('*.cs') if p.name != 'Program.cs'],
           root / 'tests/PickerUiTests.cs']
images = sorted((root / 'native/samples').glob('*.png'))
with tempfile.TemporaryDirectory(prefix="aes-wpf-") as td:
    work = Path(td)
    exe = work / 'TestWpf.exe'
    sequences = work / 'sequences.txt'
    sequences.write_text('\n'.join(row.split('\t')[1] for row in (root / 'picker/data/catalog.tsv').read_text('utf-8').splitlines()), encoding='utf-8')
    version = (root / 'VERSION').read_text().strip().split('-')[0]
    (work / 'Version.cs').write_text('[assembly: System.Reflection.AssemblyVersion("' + version + '.0")]')
    assets = root / '.build/picker/picker-assets.zip'
    if not assets.exists():
        subprocess.run([sys.executable, 'scripts/build-picker-assets.py', '--output', assets], cwd=root, check=True)
    run = subprocess.run([compiler, '/nologo', '/target:exe', '/langversion:5', '/optimize+', '/out:' + str(exe),
                          '/r:System.Windows.Forms.dll', '/r:System.Drawing.dll', '/r:System.IO.Compression.dll',
                          '/win32manifest:native/picker/app.manifest', '/resource:fonts.lock.json,Aes.Lock',
                          '/resource:native/views/Main.xaml,Aes.Main.xaml', f'/resource:{sequences},Aes.Sequences',
                          f'/resource:{assets},AesPicker.Assets', *[f'/resource:{p},Aes.{p.name}' for p in images],
                          *options, *sources, work / 'Version.cs'], cwd=root)
    if run.returncode:
        sys.exit(run.returncode)
    (work / 'bin').mkdir()
    (work / 'bin/PanelController.exe').write_bytes((root / 'bin/PanelController.exe').read_bytes())
    env = dict(os.environ, LOCALAPPDATA=str(work), AES_PICKER_TEST_MODE='1')
    sys.exit(subprocess.run([exe, *sys.argv[1:]], cwd=root, env=env).returncode)
