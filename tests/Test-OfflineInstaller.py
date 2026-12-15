"""Offline installer build-contract tests that do not need the 256 MiB font."""
from __future__ import annotations

import importlib.util
import json
import tempfile
import unittest
from pathlib import Path


ROOT = Path(__file__).resolve().parents[1]
SPEC = importlib.util.spec_from_file_location("build_installer", ROOT / "scripts" / "build-installer.py")
assert SPEC is not None and SPEC.loader is not None
BUILD = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(BUILD)


def fake_members() -> dict[str, bytes]:
    resources = {"schemaVersion": 1, "offline": True, "resources": []}
    members = {
        "fonts.lock.json": b"{}\n",
        "offline-resources.json": (json.dumps(resources) + "\n").encode("utf-8"),
        "AppleEmojiSwitcher.ps1": b"# gui\n",
        "AppleEmojiSwitcher.exe": b"MZ\0\0",
        "启动.vbs": b"' gui launcher\n",
        "表情面板.vbs": b"' panel launcher\n",
        "bin/PanelController.exe": b"MZ\0\0",
    }
    for category, names in {
        "font": ["AppleColorEmoji-Windows.ttf"],
        "runtime": ["python.zip"],
        "wheels": ["fonttools.whl", "uharfbuzz.whl", "pillow.whl"],
        "unicode": ["emoji-test.txt", "emoji-sequences.txt", "emoji-zwj-sequences.txt", "emoji-variation-sequences.txt"],
    }.items():
        for name in names:
            members[f"resources/{category}/{name}"] = f"{category}/{name}".encode("ascii")
    return members


class OfflineInstallerTests(unittest.TestCase):
    def test_payload_has_nine_resources_and_owner_proof(self) -> None:
        payload = BUILD.payload_members("1.4.1", fake_members())
        self.assertEqual(9, sum(name.startswith("resources/") for name in payload))
        self.assertIn(BUILD.INSTALLER_MANIFEST_NAME, payload)
        self.assertNotIn(BUILD.OWNER_MARKER_NAME, payload)
        manifest = json.loads(payload[BUILD.INSTALLER_MANIFEST_NAME])
        self.assertEqual(BUILD.PRODUCT_ID, manifest["product"])
        self.assertEqual("1.4.1", manifest["version"])
        marker = BUILD.manifest_payload("1.4.1", fake_members())[1]
        self.assertEqual("AppleEmojiSwitcherOffline", marker.splitlines()[0].decode())

    def test_generated_include_has_exact_deletes_not_recursive_deletion(self) -> None:
        payload = BUILD.payload_members("1.4.1", fake_members())
        with tempfile.TemporaryDirectory() as temporary:
            stage = Path(temporary) / "payload"
            stage.mkdir()
            BUILD.stage_members(stage, payload)
            include = BUILD.render_payload_include(stage, payload)
        self.assertIn('File /oname=AppleColorEmoji-Windows.ttf', include)
        self.assertIn('Call ${Callback}', include)
        self.assertIn('Push "resources"', include)
        self.assertIn('!macro AesPreflightExistingFiles Callback', include)
        self.assertIn('Delete "$INSTDIR\\resources\\font\\AppleColorEmoji-Windows.ttf"', include)
        self.assertIn('RMDir "$INSTDIR\\resources\\font"', include)
        self.assertNotIn("RMDir /r", include)
        self.assertNotIn("File /r", include)

    def test_rejects_incomplete_or_unsafe_members(self) -> None:
        incomplete = fake_members()
        incomplete.pop("resources/unicode/emoji-test.txt")
        with self.assertRaisesRegex(ValueError, "nine fixed resources"):
            BUILD.validate_offline_members(incomplete)
        unsafe = fake_members()
        unsafe["resources/font/../escape.ttf"] = unsafe.pop("resources/font/AppleColorEmoji-Windows.ttf")
        with self.assertRaisesRegex(ValueError, "Unsafe"):
            BUILD.validate_offline_members(unsafe)

    def test_template_guards_scope_and_silent_smoke_flags(self) -> None:
        text = (ROOT / "native" / "installer" / "AppleEmojiSwitcher.nsi").read_text(encoding="utf-8")
        for required in ("Unicode true", "RequestExecutionLevel user", "SetCompressor /SOLID lzma",
                         "$LOCALAPPDATA\\Programs\\AppleEmojiSwitcher", "${RunningX64}",
                         "${AtLeastWin10}", "/NOSHORTCUTS", "/NOREGISTRY", "un.CheckOwnerMarker"):
            self.assertIn(required, text)
        self.assertIn("FileWriteUTF16LE", text)
        self.assertIn("FileReadUTF16LE", text)
        self.assertIn("AesPreflightExistingFiles", text)
        self.assertNotIn("RMDir /r", text)
        self.assertNotIn("Delete /REBOOTOK", text)


if __name__ == "__main__":
    unittest.main(verbosity=2)
