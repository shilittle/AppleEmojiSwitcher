"""Verify compact runtime packages and the complete rebuildable source tree."""
import hashlib
import importlib.util
import json
import re
import struct
from pathlib import Path
import tempfile
import unittest
from zipfile import ZipFile

ROOT = Path(__file__).resolve().parents[1]
spec = importlib.util.spec_from_file_location('aes_package', ROOT / 'scripts/package.py')
package = importlib.util.module_from_spec(spec)
spec.loader.exec_module(package)


class PortablePackages(unittest.TestCase):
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
                     'picker/data/catalog.tsv', 'picker/sources/emoji-test-18.0.0.txt'):
            self.assertIn(name, members)
        self.assertFalse(any(n.endswith(('.exe', '.dll', '.pdb')) for n in members))
        runtime = package.package_members(ROOT, 'gui')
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
