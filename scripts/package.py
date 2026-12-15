"""Build runtime ZIPs, the complete source ZIP, and a standalone offline EXE.

Usage: python scripts/package.py --variant all [--output-dir dist]
       python scripts/package.py --variant offline --resource-cache CACHE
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
PINNED_APPLE_FILENAME = 'AppleColorEmoji-Windows.ttf'
CLI_LIMIT = 64 * 1024
OFFLINE_RESOURCE_CATEGORIES = ('font', 'runtime', 'wheels', 'unicode')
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


def package_members(root: Path, variant: str, resource_cache: Path | None = None) -> dict[str, bytes]:
    if variant == 'source':
        return source_members(root)
    if variant == 'offline':
        if resource_cache is None:
            raise ValueError('offline package requires a resource cache')
        return offline_members(root, resource_cache)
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
    names = ['AppleEmojiSwitcher.exe', 'AppleEmojiSwitcher.ps1', 'AppleEmojiSwitcher.Cli.ps1', 'aes.cmd', '启动.vbs',
             'panel.cmd', 'AppleEmojiSwitcher.Panel.ps1',
             '应用显示验收.html', 'fonts.lock.json', 'VERSION', 'README.md', 'VALIDATION.md',
             'SOURCES.md', 'THIRD_PARTY.md', 'CHANGELOG.md',
             'docs/images/windows-vs-apple.png', 'docs/images/panel-2.0.0.png', 'docs/images/main-2.0.0.png']
    suffixes = {'.py', '.ps1', '.psm1', '.cs', '.md', '.json', '.txt', '.html', '.png'}
    for folder in ('builder', 'lib'):
        names.extend(path.relative_to(root).as_posix() for path in (root / folder).rglob('*')
                     if path.is_file() and path.suffix in suffixes
                     and not {'__pycache__', '.build', '.analysis'} & set(path.parts))
    names.extend(('docs/CLI.md', 'docs/PANEL.md', 'docs/OFFLINE-INSTALLER.md', 'docs/面板验收.html',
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
                '.tsv', '.txt', '.html', '.manifest', '.png', '.ico', '.nsi', '.nsh', '.xaml'}
    excluded = {'__pycache__', '.build', '.analysis'}
    for folder in ('builder', 'lib', 'native', 'tests', 'scripts', 'docs', 'picker'):
        names.extend(path.relative_to(root).as_posix() for path in (root / folder).rglob('*')
                     if path.is_file() and path.suffix in suffixes and not excluded.intersection(path.parts))
    return {name: read_source(root, name) for name in sorted(set(names))}


def _safe_offline_filename(value: object, category: str) -> str:
    """Return a lock filename that can be safely placed below resources/."""
    if not isinstance(value, str) or not value or value in ('.', '..'):
        raise ValueError(f'Invalid offline resource filename for {category}')
    if '/' in value or '\\' in value or Path(value).name != value:
        raise ValueError(f'Unsafe offline resource filename for {category}: {value!r}')
    return value


def _offline_lock_entries(root: Path) -> list[tuple[str, dict]]:
    """Read the complete GUI lock and return resources in cache directory order."""
    try:
        lock = json.loads(read_source(root, 'fonts.lock.json').decode('utf-8-sig'))
    except (UnicodeDecodeError, json.JSONDecodeError, TypeError) as exc:
        raise ValueError('fonts.lock.json is not valid JSON for the offline package') from exc
    if not isinstance(lock, dict) or lock.get('version') != 1:
        raise ValueError('Offline package requires fonts.lock.json version 1')

    font = lock.get('font')
    if not isinstance(font, dict):
        raise ValueError('Offline package lock is missing the font entry')
    if (font.get('sha256') != PINNED_APPLE_SHA256 or
            font.get('size') != PINNED_APPLE_BYTES or
            font.get('filename') != PINNED_APPLE_FILENAME):
        raise ValueError('Font lock differs from the audited pinned release')

    entries: list[tuple[str, dict]] = [('font', font)]
    for category in ('runtime', 'wheels', 'unicode'):
        value = lock.get(category)
        if category == 'runtime':
            category_entries = [value]
        else:
            category_entries = value if isinstance(value, list) else []
        if not category_entries or any(not isinstance(entry, dict) for entry in category_entries):
            raise ValueError(f'Offline package lock is missing {category} resources')
        entries.extend((category, entry) for entry in category_entries)

    seen: set[tuple[str, str]] = set()
    for category, entry in entries:
        filename = _safe_offline_filename(entry.get('filename'), category)
        sha256 = entry.get('sha256')
        size = entry.get('size')
        if not isinstance(sha256, str) or re.fullmatch(r'[0-9a-fA-F]{64}', sha256) is None:
            raise ValueError(f'Invalid SHA-256 in offline lock for {category}/{filename}')
        if isinstance(size, bool) or not isinstance(size, int) or size < 0:
            raise ValueError(f'Invalid size in offline lock for {category}/{filename}')
        key = (category, filename)
        if key in seen:
            raise ValueError(f'Duplicate offline resource in lock: {category}/{filename}')
        seen.add(key)
    return entries


def _read_offline_resource(resource_cache: Path, category: str, entry: dict) -> tuple[str, bytes]:
    filename = _safe_offline_filename(entry.get('filename'), category)
    category_root = resource_cache / category
    if category_root.is_symlink() or not category_root.is_dir():
        raise ValueError(f'Missing offline resource category: {category}')
    path = category_root / filename
    if path.is_symlink() or not path.is_file():
        raise ValueError(f'Missing offline resource: {category}/{filename}')
    data = path.read_bytes()
    expected_size = entry['size']
    if len(data) != expected_size:
        raise ValueError(
            f'Offline resource size mismatch for {category}/{filename}: '
            f'expected {expected_size}, got {len(data)}')
    expected_sha = entry['sha256'].lower()
    actual_sha = hashlib.sha256(data).hexdigest()
    if actual_sha != expected_sha:
        raise ValueError(
            f'Offline resource SHA-256 mismatch for {category}/{filename}: '
            f'expected {expected_sha}, got {actual_sha}')
    return filename, data


def offline_members(root: Path, resource_cache: Path) -> dict[str, bytes]:
    """Build GUI members plus every verified resource needed for offline setup.

    ``resource_cache`` uses the same category/filename layout as the runtime
    cache: ``font``, ``runtime``, ``wheels`` and ``unicode``.  Every file is
    checked against the complete GUI lock before it can enter the archive.
    The function is intentionally public so the NSIS installer builder can
    reuse the exact membership and verification rules.
    """
    cache = Path(resource_cache)
    if cache.is_symlink() or not cache.is_dir():
        raise ValueError(f'Offline resource cache does not exist: {cache}')
    members = package_members(root, 'gui')
    for category, entry in _offline_lock_entries(root):
        filename, data = _read_offline_resource(cache, category, entry)
        members[f'resources/{category}/{filename}'] = data
    members['offline-resources.json'] = b'{"schemaVersion":1,"offline":true}\n'
    return members


def standalone(root: Path, output: Path, version: str) -> dict:
    data = read_source(root, 'bin/PanelController.exe')
    if b'AesPicker.Assets' not in data:
        raise ValueError('Standalone EXE requires embedded assets')
    target = output / f'AppleEmojiPanel-{version}.exe'
    target.write_bytes(data)
    checksum = hashlib.sha256(data).hexdigest()
    target.with_suffix('.exe.sha256').write_text(checksum + '  ' + target.name + '\n', encoding='ascii')
    return {'variant': 'exe', 'archive': str(target), 'files': 1, 'bytes': len(data), 'sha256': checksum}


def build(root: Path, output: Path, version: str, variant: str,
          resource_cache: Path | None = None) -> dict:
    members = package_members(root, variant, resource_cache=resource_cache)
    manifest = ''.join(hashlib.sha256(data).hexdigest() + '  ' + name + '\n'
                       for name, data in sorted(members.items()))
    members['manifest.sha256'] = manifest.encode('utf-8')
    prefix = {'cli': 'AppleEmojiSwitcher-CLI', 'panel': 'AppleEmojiSwitcher-Panel',
              'gui': 'AppleEmojiSwitcher', 'source': 'AppleEmojiSwitcher-Source',
              'offline': 'AppleEmojiSwitcher-Offline'}[variant]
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
    parser.add_argument('--variant', choices=('gui', 'cli', 'panel', 'source', 'offline', 'exe', 'all'), default='all')
    parser.add_argument('--resource-cache', type=Path,
                        help='Verified resource cache for --variant offline')
    args = parser.parse_args()
    if args.variant == 'offline' and args.resource_cache is None:
        parser.error('--resource-cache is required for --variant offline')
    if args.resource_cache is not None and args.variant != 'offline':
        parser.error('--resource-cache is only valid with --variant offline')
    version = read_source(root, 'VERSION').decode('utf-8-sig').strip()
    if not re.fullmatch(r'\d+\.\d+\.\d+(?:-[a-zA-Z0-9.]+)?', version):
        raise ValueError('Invalid VERSION')
    output = args.output_dir.resolve()
    output.mkdir(parents=True, exist_ok=True)
    variants = ('gui', 'cli', 'panel', 'source', 'exe') if args.variant == 'all' else (args.variant,)
    if set(variants).intersection({'gui', 'panel', 'offline', 'exe'}):
        subprocess.run([sys.executable, str(root / 'scripts/build-picker.py')], check=True, cwd=root)
    if set(variants).intersection({'gui', 'offline'}):
        subprocess.run([sys.executable, str(root / 'scripts/build-desktop.py')], check=True, cwd=root)
    for variant in variants:
        result = (standalone(root, output, version) if variant == 'exe' else
                  build(root, output, version, variant,
                        resource_cache=args.resource_cache if variant == 'offline' else None))
        print(json.dumps(result, ensure_ascii=False))


if __name__ == '__main__':
    main()
