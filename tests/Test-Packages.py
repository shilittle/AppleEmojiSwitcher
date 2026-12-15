"""Verify compact runtime packages and the complete rebuildable source tree."""
import hashlib
import importlib.util
import json
import re
import struct
from copy import deepcopy
from pathlib import Path
import tempfile
import unittest
from unittest import mock
from zipfile import ZipFile

ROOT = Path(__file__).resolve().parents[1]
spec = importlib.util.spec_from_file_location('aes_package', ROOT / 'scripts/package.py')
package = importlib.util.module_from_spec(spec)
spec.loader.exec_module(package)


class PortablePackages(unittest.TestCase):
    def _offline_fixture(self, temporary):
        """Create a small lock/cache fixture without checking a font into git."""
        original = json.loads((ROOT / 'fonts.lock.json').read_text(encoding='utf-8'))
        lock = deepcopy(original)
        payloads = {}

        font_data = b'fake embedded Apple font for package verification'
        lock['font']['filename'] = package.PINNED_APPLE_FILENAME
        lock['font']['size'] = len(font_data)
        lock['font']['sha256'] = hashlib.sha256(font_data).hexdigest()
        payloads[('font', lock['font']['filename'])] = font_data

        runtime = lock['runtime']
        runtime_data = b'fake python runtime archive'
        runtime['size'] = len(runtime_data)
        runtime['sha256'] = hashlib.sha256(runtime_data).hexdigest()
        payloads[('runtime', runtime['filename'])] = runtime_data

        for category in ('wheels', 'unicode'):
            for entry in lock[category]:
                data = ('fake ' + category + ' ' + entry['filename']).encode('utf-8')
                entry['size'] = len(data)
                entry['sha256'] = hashlib.sha256(data).hexdigest()
                payloads[(category, entry['filename'])] = data

        cache = Path(temporary) / 'resource-cache'
        for (category, filename), data in payloads.items():
            destination = cache / category / filename
            destination.parent.mkdir(parents=True, exist_ok=True)
            destination.write_bytes(data)
        lock_bytes = (json.dumps(lock, ensure_ascii=False, indent=2) + '\n').encode('utf-8')
        return cache, lock_bytes, payloads

    def _with_offline_lock(self, lock_bytes):
        original_read = package.read_source

        def read_source(root, relative):
            if Path(root).resolve() == ROOT.resolve() and relative == 'fonts.lock.json':
                return lock_bytes
            return original_read(root, relative)

        return mock.patch.object(package, 'read_source', side_effect=read_source)

    def test_source_includes_installer_sources_and_normal_packages_have_no_ttf(self):
        source = package.package_members(ROOT, 'source')
        installer_files = [
            path.relative_to(ROOT).as_posix()
            for path in (ROOT / 'native' / 'installer').rglob('*')
            if path.is_file()
        ] if (ROOT / 'native' / 'installer').is_dir() else []
        for name in installer_files:
            self.assertIn(name, source)
        self.assertFalse(any(name.lower().endswith('.ttf') for name in source))
        for variant in ('cli', 'gui', 'panel'):
            self.assertFalse(any(name.lower().endswith('.ttf')
                                 for name in package.package_members(ROOT, variant)))

    def test_offline_package_bundles_every_verified_resource(self):
        with tempfile.TemporaryDirectory(prefix='AES-OfflinePackage-') as temporary:
            cache, lock_bytes, payloads = self._offline_fixture(temporary)
            with self._with_offline_lock(lock_bytes), \
                    mock.patch.object(package, 'PINNED_APPLE_SHA256',
                                       json.loads(lock_bytes)['font']['sha256']), \
                    mock.patch.object(package, 'PINNED_APPLE_BYTES',
                                       json.loads(lock_bytes)['font']['size']):
                members = package.offline_members(ROOT, cache)
                marker = json.loads(members['offline-resources.json'])
                self.assertEqual(marker, {'schemaVersion': 1, 'offline': True})
                for (category, filename), data in payloads.items():
                    self.assertEqual(members['resources/{}/{}'.format(category, filename)], data)

                output = Path(temporary) / 'dist'
                output.mkdir()
                result = package.build(ROOT, output, 'fixture', 'offline', resource_cache=cache)
                with ZipFile(result['archive']) as bundle:
                    prefix = 'AppleEmojiSwitcher-Offline/'
                    names = {name.removeprefix(prefix) for name in bundle.namelist()}
                    self.assertIn('offline-resources.json', names)
                    self.assertIn('manifest.sha256', names)
                    for (category, filename), data in payloads.items():
                        self.assertEqual(bundle.read(prefix + 'resources/{}/{}'.format(category, filename)), data)
                    for line in bundle.read(prefix + 'manifest.sha256').decode('utf-8').splitlines():
                        digest, name = line.split('  ', 1)
                        self.assertEqual(hashlib.sha256(bundle.read(prefix + name)).hexdigest(), digest)

    def test_offline_package_rejects_missing_corrupt_and_unpinned_resources(self):
        with tempfile.TemporaryDirectory(prefix='AES-OfflinePackage-') as temporary:
            cache, lock_bytes, payloads = self._offline_fixture(temporary)
            lock = json.loads(lock_bytes)
            with self._with_offline_lock(lock_bytes), \
                    mock.patch.object(package, 'PINNED_APPLE_SHA256', lock['font']['sha256']), \
                    mock.patch.object(package, 'PINNED_APPLE_BYTES', lock['font']['size']):
                missing = cache / 'runtime' / lock['runtime']['filename']
                missing.unlink()
                with self.assertRaisesRegex(ValueError, 'Missing offline resource'):
                    package.offline_members(ROOT, cache)

                cache, lock_bytes, payloads = self._offline_fixture(Path(temporary) / 'corrupt')
                corrupt_path = cache / 'unicode' / lock['unicode'][0]['filename']
                corrupt = bytearray(corrupt_path.read_bytes())
                corrupt[0] ^= 1
                corrupt_path.write_bytes(corrupt)
                with self._with_offline_lock(lock_bytes):
                    with self.assertRaisesRegex(ValueError, 'SHA-256 mismatch'):
                        package.offline_members(ROOT, cache)

                bad_lock = deepcopy(lock)
                bad_lock['font']['sha256'] = '0' * 64
                bad_lock_bytes = (json.dumps(bad_lock) + '\n').encode('utf-8')
                with self._with_offline_lock(bad_lock_bytes):
                    with self.assertRaisesRegex(ValueError, 'pinned release'):
                        package.offline_members(ROOT, cache)

    def test_gui_readme_images_are_packaged(self):
        members = package.package_members(ROOT, 'gui')
        images = re.findall(r'!\[[^\]]*\]\(([^)]+)\)', members['README.md'].decode('utf-8-sig'))
        self.assertTrue(images, 'README must contain its visual comparison')
        for image in images:
            if image.startswith(('https://', 'http://')):
                continue
            self.assertIn(image, members, 'The portable README must retain its local images')
            self.assertEqual(members[image], (ROOT / image).read_bytes())

    def test_panel_package_is_independent_and_matches_gui(self):
        if not (ROOT / 'bin/PanelController.exe').is_file():
            with self.assertRaisesRegex(ValueError, 'Missing or unsafe package file: bin/Panel'):
                package.package_members(ROOT, 'panel')
            return
        with tempfile.TemporaryDirectory(prefix='AES-PanelPackage-') as temporary:
            root = Path(temporary)
            version = (ROOT / 'VERSION').read_text().strip()
            panel = package.build(ROOT, root, version, 'panel')
            with ZipFile(panel['archive']) as bundle:
                names = {name.removeprefix('AppleEmojiSwitcher-Panel/') for name in bundle.namelist()}
                self.assertEqual(names, {*package.panel_members(ROOT), 'README.md', 'manifest.sha256'})
                self.assertEqual(sum(n.endswith('.png') for n in names), 0)
                self.assertIn(b'AesPicker.Assets', bundle.read('AppleEmojiSwitcher-Panel/bin/PanelController.exe'))
                self.assertLess(panel['bytes'], 12 * 1024 * 1024)
                self.assertNotIn('bin/PanelHook.dll', names)
                self.assertFalse(any('python' in name.lower() or 'builder/' in name or 'fonts.lock' in name for name in names))
                gui = package.package_members(ROOT, 'gui')
                for name in package.PANEL_SHARED:
                    self.assertEqual(bundle.read('AppleEmojiSwitcher-Panel/' + name), gui[name])

    def test_analysis_artifacts_are_not_shipped(self):
        with tempfile.TemporaryDirectory(prefix='AES-PackageAnalysis-') as temporary:
            root = Path(temporary)
            for name, content in package.package_members(ROOT, 'source').items():
                path = root / name
                path.parent.mkdir(parents=True, exist_ok=True)
                path.write_bytes(content)
            import shutil
            shutil.copytree(ROOT / 'picker/data', root / 'picker/data', dirs_exist_ok=True)
            analysis = root / 'native/panel/.analysis/local-process.json'
            analysis.parent.mkdir(parents=True, exist_ok=True)
            analysis.write_text('{"machineOnly":true}')
            self.assertNotIn('native/panel/.analysis/local-process.json',
                             package.package_members(root, 'source'))

    def test_source_can_rebuild_without_runtime_duplication(self):
        members = package.package_members(ROOT, 'source')
        self.assertEqual(sum(n.startswith('picker/data/images/') for n in members), 3963)
        for name in ('scripts/build-picker.py', 'scripts/build-picker-assets.py',
                     'native/picker/PickerAssets.cs', 'native/picker/PanelUi.cs',
                     'scripts/build-desktop.py', 'scripts/wpf_build.py', 'native/desktop/Manager.cs',
                     'native/views/Main.xaml', 'native/views/Picker.xaml', 'native/views/Theme.xaml',
                     'native/samples/Apple0.png', 'builder/emoji18-new.txt',
                     'picker/data/catalog.tsv', 'picker/sources/emoji-test-18.0.0.txt'):
            self.assertIn(name, members)
        self.assertFalse(any(n.endswith(('.exe', '.dll', '.pdb')) for n in members))
        runtime = package.package_members(ROOT, 'gui')
        self.assertIn("AppleEmojiSwitcher.exe", runtime)
        self.assertFalse(any(n.startswith(('native/', 'tests/', 'picker/', 'scripts/')) for n in runtime))

    def test_standalone_is_exact_release_binary(self):
        with tempfile.TemporaryDirectory(prefix='AES-Standalone-') as temporary:
            version = (ROOT / 'VERSION').read_text().strip()
            result = package.standalone(ROOT, Path(temporary), version)
            artifact = Path(result['archive'])
            data = artifact.read_bytes()
            self.assertEqual(data, (ROOT / 'bin/PanelController.exe').read_bytes())
            pe_offset = struct.unpack_from('<I', data, 0x3c)[0]
            self.assertEqual(data[pe_offset:pe_offset + 4], b'PE\0\0')
            self.assertEqual(struct.unpack_from('<H', data, pe_offset + 24 + 68)[0], 2,
                             'Double-click release must use Windows GUI subsystem, without a console flash')
            self.assertLess(result['bytes'], 12 * 1024 * 1024)
            self.assertEqual(hashlib.sha256(artifact.read_bytes()).hexdigest(), result['sha256'])
            self.assertIn(result['sha256'], artifact.with_suffix('.exe.sha256').read_text())

    def test_cli_is_minimal_and_uses_same_core(self):
        with tempfile.TemporaryDirectory(prefix='AES-Packages-') as temporary:
            directory = Path(temporary)
            version = (ROOT / 'VERSION').read_text().strip()
            cli = package.build(ROOT, directory, version, 'cli')
            gui = package.build(ROOT, directory, version, 'gui')
            self.assertLessEqual(cli['bytes'], 64 * 1024)
            self.assertLess(cli['bytes'], gui['bytes'])
            with ZipFile(cli['archive']) as c, ZipFile(gui['archive']) as g:
                names = {str(Path(n).relative_to('AppleEmojiSwitcher-CLI')).replace('\\', '/') for n in c.namelist()}
                self.assertEqual(names, {'aes.cmd', 'AppleEmojiSwitcher.Cli.ps1', 'VERSION', 'README.md',
                                         'fonts.lock.json', 'manifest.sha256', *package.CLI_SHARED})
                for name in package.CLI_SHARED:
                    self.assertEqual(c.read('AppleEmojiSwitcher-CLI/' + name), g.read('AppleEmojiSwitcher/' + name))
                lock = json.loads(c.read('AppleEmojiSwitcher-CLI/fonts.lock.json'))
                self.assertEqual(set(lock), {'version', 'font'})
                self.assertEqual(lock['font'], json.loads((ROOT / 'fonts.lock.json').read_text())['font'])
                for bundle, prefix in ((c, 'AppleEmojiSwitcher-CLI/'), (g, 'AppleEmojiSwitcher/')):
                    for line in bundle.read(prefix + 'manifest.sha256').decode().splitlines():
                        digest, name = line.split('  ', 1)
                        self.assertEqual(hashlib.sha256(bundle.read(prefix + name)).hexdigest(), digest)
            self.assertEqual(cli['sha256'], package.build(ROOT, directory, version, 'cli')['sha256'])


if __name__ == '__main__':
    unittest.main(verbosity=2)
