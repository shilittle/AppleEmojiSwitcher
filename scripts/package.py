"""Build runtime ZIPs, the complete source ZIP, and a standalone offline EXE.

Usage: python scripts/package.py --variant all [--output-dir dist]
Development inputs are shipped once in the source ZIP, separately from runtime.
"""
from __future__ import annotations

import argparse
import hashlib
import json
import re
import subprocess
import sys
from pathlib import Path
from zipfile import ZipFile, ZipInfo, ZIP_DEFLATED

PINNED_APPLE_SHA256 = '18e48f1785564fbf511241e0963b265057bfe742036d8543406c6ce07e48ec0b'
PINNED_APPLE_BYTES = 256391076
CLI_LIMIT = 64 * 1024
CLI_SHARED = ('lib/Common.ps1', 'lib/SystemTransaction.psm1',
              'lib/NativeTransaction.cs', 'lib/Finalize-Transaction.ps1')
PANEL_SHARED = ('panel.cmd', 'AppleEmojiSwitcher.Panel.ps1', 'lib/Panel.ps1', 'lib/Common.ps1',
                'bin/PanelController.exe', 'VERSION', '表情面板.vbs',
                'docs/PANEL-ACCEPTANCE.md', 'docs/PANEL-VALIDATION.md', 'THIRD_PARTY.md')


def panel_members(root: Path) -> dict[str, bytes]:
    members = {name: read_source(root, name) for name in PANEL_SHARED}
    if b'AesPicker.Assets' not in members['bin/PanelController.exe']:
        raise ValueError('PanelController.exe lacks embedded assets; run scripts/build-picker.py')
    for name in ('LICENSE.txt', 'NOTO-LICENSE.txt'):
        members['licenses/' + name] = read_source(root, 'picker/data/' + name)
    return members


def read_source(root: Path, relative: str) -> bytes:
    path = root / relative
    if not path.is_file() or path.is_symlink():
        raise ValueError(f'Missing or unsafe package file: {relative}')
    return path.read_bytes()


def package_members(root: Path, variant: str) -> dict[str, bytes]:
    if variant == 'source':
        return source_members(root)
    if variant == 'panel':
        members = panel_members(root)
        members['README.md'] = read_source(root, 'docs/PANEL.md')
        return members
    lock = json.loads(read_source(root, 'fonts.lock.json').decode('utf-8-sig'))
    if lock['font']['sha256'] != PINNED_APPLE_SHA256 or lock['font']['size'] != PINNED_APPLE_BYTES:
        raise ValueError('Font lock differs from the audited pinned release')
    if variant == 'cli':
        names = ['aes.cmd', 'AppleEmojiSwitcher.Cli.ps1', 'VERSION', *CLI_SHARED]
        members = {name: read_source(root, name) for name in names}
        members['README.md'] = read_source(root, 'docs/CLI.md')
        members['fonts.lock.json'] = (json.dumps({'version': lock['version'], 'font': lock['font']},
                                                ensure_ascii=False, indent=2) + '\n').encode('utf-8')
        return members
    names = ['AppleEmojiSwitcher.ps1', 'AppleEmojiSwitcher.Cli.ps1', 'aes.cmd', '启动.vbs',
             'panel.cmd', 'AppleEmojiSwitcher.Panel.ps1',
             '应用显示验收.html', 'fonts.lock.json', 'VERSION', 'README.md', 'VALIDATION.md',
             'SOURCES.md', 'THIRD_PARTY.md', 'CHANGELOG.md',
             'docs/images/windows-vs-apple.png', 'docs/images/panel-1.4.0.png']
    suffixes = {'.py', '.ps1', '.psm1', '.cs', '.md', '.json', '.txt', '.html', '.png'}
    for folder in ('builder', 'lib'):
        names.extend(path.relative_to(root).as_posix() for path in (root / folder).rglob('*')
                     if path.is_file() and path.suffix in suffixes
                     and not {'__pycache__', '.build', '.analysis'} & set(path.parts))
    names.extend(('docs/CLI.md', 'docs/PANEL.md', 'docs/面板验收.html',
                  'docs/images/windows-vs-apple.json'))
    names.append('bin/EmojiRender.exe')
    members = {name: read_source(root, name) for name in sorted(set(names))}
    members.update(panel_members(root))
    return members


def source_members(root: Path) -> dict[str, bytes]:
    """A rebuildable source tree, including original previews, without binaries/caches."""
    names = ['AppleEmojiSwitcher.ps1', 'AppleEmojiSwitcher.Cli.ps1', 'aes.cmd', '启动.vbs',
             'panel.cmd', 'AppleEmojiSwitcher.Panel.ps1', '表情面板.vbs',
             '应用显示验收.html', 'fonts.lock.json', 'VERSION', 'README.md', 'VALIDATION.md',
             'SOURCES.md', 'THIRD_PARTY.md', 'CHANGELOG.md', '.gitattributes', '.gitignore']
    suffixes = {'.py', '.ps1', '.psm1', '.cs', '.c', '.cpp', '.h', '.cmd', '.md', '.json',
                '.tsv', '.txt', '.html', '.manifest', '.png', '.ico'}
    excluded = {'__pycache__', '.build', '.analysis'}
    for folder in ('builder', 'lib', 'native', 'tests', 'scripts', 'docs', 'picker'):
        names.extend(path.relative_to(root).as_posix() for path in (root / folder).rglob('*')
                     if path.is_file() and path.suffix in suffixes and not excluded.intersection(path.parts))
    return {name: read_source(root, name) for name in sorted(set(names))}


def standalone(root: Path, output: Path, version: str) -> dict:
    data = read_source(root, 'bin/PanelController.exe')
    if b'AesPicker.Assets' not in data:
        raise ValueError('Standalone EXE requires embedded assets')
    target = output / f'AppleEmojiPanel-{version}.exe'
    target.write_bytes(data)
    checksum = hashlib.sha256(data).hexdigest()
    target.with_suffix('.exe.sha256').write_text(checksum + '  ' + target.name + '\n', encoding='ascii')
    return {'variant': 'exe', 'archive': str(target), 'files': 1, 'bytes': len(data), 'sha256': checksum}


def build(root: Path, output: Path, version: str, variant: str) -> dict:
    members = package_members(root, variant)
    manifest = ''.join(hashlib.sha256(data).hexdigest() + '  ' + name + '\n'
                       for name, data in sorted(members.items()))
    members['manifest.sha256'] = manifest.encode('utf-8')
    prefix = {'cli': 'AppleEmojiSwitcher-CLI', 'panel': 'AppleEmojiSwitcher-Panel',
              'gui': 'AppleEmojiSwitcher', 'source': 'AppleEmojiSwitcher-Source'}[variant]
    archive = output / f'{prefix}-{version}.zip'
    with ZipFile(archive, 'w', ZIP_DEFLATED, compresslevel=9) as bundle:
        for name, data in sorted(members.items()):
            info = ZipInfo(prefix + '/' + name, date_time=(2026, 1, 1, 0, 0, 0))
            info.compress_type = ZIP_DEFLATED
            info.external_attr = 0o100644 << 16
            bundle.writestr(info, data, compress_type=ZIP_DEFLATED, compresslevel=9)
    with ZipFile(archive) as bundle:
        if bundle.testzip() is not None:
            raise ValueError('Archive integrity check failed')
        for line in manifest.splitlines():
            expected, name = line.split('  ', 1)
            if hashlib.sha256(bundle.read(prefix + '/' + name)).hexdigest() != expected:
                raise ValueError(f'Archive hash mismatch: {name}')
    size = archive.stat().st_size
    if variant == 'cli' and size > CLI_LIMIT:
        raise ValueError(f'CLI archive exceeds 64 KiB: {size} bytes')
    checksum = hashlib.sha256(archive.read_bytes()).hexdigest()
    archive.with_suffix('.zip.sha256').write_text(checksum + '  ' + archive.name + '\n', encoding='ascii')
    return {'variant': variant, 'archive': str(archive), 'files': len(members),
            'bytes': size, 'sha256': checksum}


def main() -> None:
    root = Path(__file__).resolve().parents[1]
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--output-dir', type=Path, default=root / 'dist')
    parser.add_argument('--variant', choices=('gui', 'cli', 'panel', 'source', 'exe', 'all'), default='all')
    args = parser.parse_args()
    version = read_source(root, 'VERSION').decode('utf-8-sig').strip()
    if not re.fullmatch(r'\d+\.\d+\.\d+(?:-[a-zA-Z0-9.]+)?', version):
        raise ValueError('Invalid VERSION')
    output = args.output_dir.resolve()
    output.mkdir(parents=True, exist_ok=True)
    variants = ('gui', 'cli', 'panel', 'source', 'exe') if args.variant == 'all' else (args.variant,)
    if set(variants).intersection({'gui', 'panel', 'exe'}):
        subprocess.run([sys.executable, str(root / 'scripts/build-picker.py')], check=True, cwd=root)
    for variant in variants:
        result = standalone(root, output, version) if variant == 'exe' else build(root, output, version, variant)
        print(json.dumps(result, ensure_ascii=False))


if __name__ == '__main__':
    main()
