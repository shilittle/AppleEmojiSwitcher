"""Build the WPF desktop application with the Windows Framework compiler."""
from pathlib import Path
import hashlib
import os
import re
import subprocess

from wpf_build import wpf_inputs

ROOT = Path(__file__).resolve().parents[1]


def build():
    version = (ROOT / 'VERSION').read_text(encoding='utf-8-sig').strip()
    if not re.fullmatch(r'\d+\.\d+\.\d+(?:-[a-zA-Z0-9.]+)?', version):
        raise ValueError('Invalid version')
    compiler = Path(os.environ['SystemRoot']) / 'Microsoft.NET/Framework64/v4.0.30319/csc.exe'
    work = ROOT / '.build/desktop'
    work.mkdir(parents=True, exist_ok=True)
    source = work / 'Version.cs'
    source.write_text('using System.Reflection;\n[assembly: AssemblyVersion("' + version.split('-')[0] + '.0")]\n',
                      encoding='utf-8')
    catalog = ROOT / 'picker/data/catalog.tsv'
    sequences = work / 'sequences.txt'
    sequences.write_text('\n'.join(row.split('\t')[1] for row in catalog.read_text(encoding='utf-8').splitlines()),
                         encoding='utf-8')
    shared, options, markup = wpf_inputs(ROOT, compiler, 'Main')
    images = [ROOT / 'native/samples' / f'{style}{i}.png' for style in ('Windows', 'Apple') for i in range(8)]
    target = ROOT / 'AppleEmojiSwitcher.exe'
    sources = [*sorted((ROOT / 'native/desktop').glob('*.cs')), source, *shared]
    inputs = [*sources, *markup, *images, sequences, ROOT / 'fonts.lock.json', ROOT / 'native/picker/panel.ico',
              ROOT / 'native/picker/app.manifest', ROOT / 'scripts/wpf_build.py', Path(__file__), compiler]
    stamp = work / 'inputs'
    fingerprint = hashlib.sha256(b''.join(hashlib.sha256(p.read_bytes()).digest() for p in inputs)).hexdigest()
    if target.exists() and stamp.exists() and stamp.read_text() == fingerprint + hashlib.sha256(target.read_bytes()).hexdigest():
        print(f'{target.name} {version} (cached)')
        return
    subprocess.run([str(compiler), '/nologo', '/target:winexe', '/platform:x64', '/langversion:5', '/optimize+',
                    '/out:' + str(work / target.name), '/win32manifest:native/picker/app.manifest',
                    '/win32icon:native/picker/panel.ico', '/r:System.IO.Compression.dll', '/r:System.Windows.Forms.dll', '/r:System.Drawing.dll',
                    '/resource:fonts.lock.json,Aes.Lock', f'/resource:{sequences},Aes.Sequences',
                    *[f'/resource:{image},Aes.{image.name}' for image in images],
                    *options, *map(str, sources)], cwd=ROOT, check=True)
    os.replace(work / target.name, target)
    stamp.write_text(fingerprint + hashlib.sha256(target.read_bytes()).hexdigest())
    print(f'{target.name} {version} ({target.stat().st_size} bytes)')


if __name__ == '__main__':
    build()
