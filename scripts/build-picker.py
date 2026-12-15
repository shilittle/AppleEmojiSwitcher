"""Build the framework-only panel with embedded assets and an incremental cache.

Requires Python + Pillow and Windows' Framework C# compiler on the build machine.
No SDK, NuGet restore, resource directory copy, or runtime download is needed.
"""
from __future__ import annotations

import argparse
import hashlib
import json
import os
from pathlib import Path
import re
import subprocess
import sys
from wpf_build import wpf_inputs

ROOT = Path(__file__).resolve().parents[1]


def digest(path: Path) -> str:
    return hashlib.sha256(path.read_bytes()).hexdigest()


def build(root: Path = ROOT, stub: bool = False, force: bool = False) -> dict:
    framework = Path(os.environ.get('SystemRoot', r'C:\Windows')) / 'Microsoft.NET'
    compiler = framework / 'Framework64/v4.0.30319/csc.exe'
    if not compiler.is_file():
        compiler = framework / 'Framework/v4.0.30319/csc.exe'
    if not compiler.is_file():
        raise RuntimeError('Windows .NET Framework 4.x C# compiler was not found')
    version = (root / 'VERSION').read_text(encoding='utf-8-sig').strip()
    if not re.fullmatch(r'\d+\.\d+\.\d+(?:-[a-zA-Z0-9.]+)?', version):
        raise ValueError('Invalid VERSION')
    build_dir = root / '.build/picker'
    build_dir.mkdir(parents=True, exist_ok=True)
    source_dir = root / 'native/picker'
    assets = build_dir / 'picker-assets.zip'
    if not stub:
        subprocess.run([sys.executable, str(root / 'scripts/build-picker-assets.py'),
                        '--output', str(assets)], check=True, cwd=root)
    sources = [source_dir / 'Program.cs', source_dir / 'Lifecycle.cs'] if stub else sorted(source_dir.glob('*.cs'))
    version_source = build_dir / 'Version.cs'
    numeric_version = version.split('-')[0] + '.0'
    version_source.write_text('using System.Reflection;\n'
                              f'[assembly: AssemblyVersion("{numeric_version}")]\n'
                              f'[assembly: AssemblyFileVersion("{numeric_version}")]\n', encoding='utf-8')
    sources.append(version_source)
    name = 'PanelController.LifecycleTest.exe' if stub else 'PanelController.exe'
    output = root / 'bin' / name
    stamp = build_dir / (name + '.build.json')
    inputs = [*sources, source_dir / 'app.manifest', source_dir / 'panel.ico', Path(__file__), compiler]
    if not stub:
        shared, wpf_args, markup = wpf_inputs(root, compiler, 'Picker')
        sources.extend(shared)
        inputs.extend([assets, *shared, *markup, root / 'scripts/wpf_build.py'])
    fingerprint = hashlib.sha256('\n'.join(digest(path) for path in inputs).encode('ascii')).hexdigest()
    if not force and output.is_file() and stamp.is_file():
        try:
            cached = json.loads(stamp.read_text(encoding='utf-8'))
            if cached['fingerprint'] == fingerprint and cached['sha256'] == digest(output):
                return dict(cached, cached=True, executable=str(output))
        except (ValueError, KeyError):
            pass
    staging = build_dir / name
    arguments = [str(compiler), '/nologo', '/target:exe' if stub else '/target:winexe',
                 '/platform:anycpu', '/langversion:5', '/optimize+',
                 '/out:' + str(staging), '/win32manifest:' + str(source_dir / 'app.manifest'),
                 '/win32icon:' + str(source_dir / 'panel.ico'),
                 '/r:System.dll', '/r:System.Core.dll', '/r:System.Drawing.dll',
                 '/r:System.Windows.Forms.dll', '/r:System.IO.Compression.dll']
    if stub:
        arguments.append('/define:AES_LIFECYCLE_STUB')
    else:
        arguments.extend(wpf_args)
        arguments.append('/resource:' + str(assets) + ',AesPicker.Assets')
    subprocess.run([*arguments, *map(str, sources)], check=True, cwd=root)
    output.parent.mkdir(parents=True, exist_ok=True)
    try:
        os.replace(staging, output)
    except PermissionError as exc:
        raise RuntimeError('Close the running development panel before rebuilding bin/' + name) from exc
    result = {'version': version, 'fingerprint': fingerprint, 'sha256': digest(output),
              'bytes': output.stat().st_size}
    stamp.write_text(json.dumps(result, indent=2) + '\n', encoding='utf-8')
    return dict(result, cached=False, executable=str(output))


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--lifecycle-stub', action='store_true')
    parser.add_argument('--force', action='store_true')
    options = parser.parse_args()
    print(json.dumps(build(stub=options.lifecycle_stub, force=options.force)))
