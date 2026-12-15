"""Build the compact, per-user offline NSIS installer.

The installer deliberately bundles the exact resources locked in
``fonts.lock.json``.  It never downloads resources and does not apply a font
transaction itself; the installed GUI retains the existing explicit
``一键替换`` action.

Usage:
    python scripts/build-installer.py --resource-cache "$env:LOCALAPPDATA\\AppleEmojiSwitcher\\cache"
"""
from __future__ import annotations

import argparse
import hashlib
import importlib.util
import json
import os
import re
import shutil
import subprocess
import sys
import tempfile
from pathlib import Path, PurePosixPath
from typing import Mapping


PRODUCT_ID = "AppleEmojiSwitcherOffline"
PRODUCT_NAME = "Apple Emoji Switcher"
OFFLINE_RESOURCES_NAME = "offline-resources.json"
INSTALLER_MANIFEST_NAME = "installer-manifest.json"
OWNER_MARKER_NAME = "installer-owner.txt"
DEFAULT_CACHE_RELATIVE = Path("AppleEmojiSwitcher") / "cache"
VERSION_RE = re.compile(r"\d+\.\d+\.\d+(?:-[A-Za-z0-9.]+)?\Z")


def read_version(root: Path) -> str:
    version = (root / "VERSION").read_text(encoding="utf-8-sig").strip()
    if not VERSION_RE.fullmatch(version):
        raise ValueError(f"Invalid VERSION: {version!r}")
    return version


def version4(version: str) -> str:
    match = re.fullmatch(r"(\d+)\.(\d+)\.(\d+)(?:-[A-Za-z0-9.]+)?", version)
    if match is None:
        raise ValueError(f"Cannot form Windows version from {version!r}")
    return ".".join((*match.groups(), "0"))


def sha256_bytes(data: bytes) -> str:
    return hashlib.sha256(data).hexdigest()


def safe_member_path(name: str) -> PurePosixPath:
    path = PurePosixPath(name)
    if not name or path.is_absolute() or "\\" in name or ".." in path.parts or "." in path.parts:
        raise ValueError(f"Unsafe offline member path: {name!r}")
    if any(not segment for segment in path.parts):
        raise ValueError(f"Unsafe offline member path: {name!r}")
    return path


def validate_offline_members(members: Mapping[str, bytes]) -> dict[str, bytes]:
    """Validate the package contract before staging content for NSIS."""
    if not members:
        raise ValueError("Offline package has no members")
    normalized: dict[str, bytes] = {}
    for raw_name, data in members.items():
        name = safe_member_path(raw_name).as_posix()
        if name in normalized:
            raise ValueError(f"Duplicate offline member: {name}")
        if not isinstance(data, bytes):
            raise TypeError(f"Offline member {name} is not bytes")
        normalized[name] = data

    required = {"fonts.lock.json", OFFLINE_RESOURCES_NAME, "AppleEmojiSwitcher.exe", "AppleEmojiSwitcher.ps1", "启动.vbs",
                "表情面板.vbs", "bin/PanelController.exe"}
    missing = sorted(required.difference(normalized))
    if missing:
        raise ValueError(f"Offline package misses required members: {', '.join(missing)}")

    resource_entries = [name for name in normalized if name.startswith("resources/")]
    if len(resource_entries) != 9:
        raise ValueError(f"Offline package must include nine fixed resources, got {len(resource_entries)}")
    allowed_categories = {"font", "runtime", "wheels", "unicode"}
    for name in resource_entries:
        parts = PurePosixPath(name).parts
        if len(parts) != 3 or parts[1] not in allowed_categories:
            raise ValueError(f"Unexpected offline resource path: {name}")

    try:
        resources = json.loads(normalized[OFFLINE_RESOURCES_NAME].decode("utf-8-sig"))
    except (UnicodeDecodeError, json.JSONDecodeError) as error:
        raise ValueError("offline-resources.json is invalid") from error
    if resources.get("schemaVersion") != 1 or resources.get("offline") is not True:
        raise ValueError("offline-resources.json is not the schemaVersion=1 offline manifest")
    return normalized


def load_package_module(root: Path):
    spec = importlib.util.spec_from_file_location("aes_package", root / "scripts" / "package.py")
    if spec is None or spec.loader is None:
        raise RuntimeError("Cannot load scripts/package.py")
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


def collect_members(root: Path, resource_cache: Path) -> dict[str, bytes]:
    package = load_package_module(root)
    callback = getattr(package, "offline_members", None)
    if not callable(callback):
        raise RuntimeError("scripts/package.py does not export offline_members(root, resource_cache)")
    return validate_offline_members(callback(root, resource_cache))


def manifest_payload(version: str, members: Mapping[str, bytes]) -> tuple[bytes, bytes]:
    """Return the installed manifest and its compact, line-oriented owner proof."""
    file_entries = [
        {"path": name, "sha256": sha256_bytes(data), "size": len(data)}
        for name, data in sorted(members.items())
    ]
    manifest = {
        "schemaVersion": 1,
        "product": PRODUCT_ID,
        "version": version,
        "files": file_entries,
    }
    manifest_bytes = (json.dumps(manifest, ensure_ascii=False, indent=2, sort_keys=True) + "\n").encode("utf-8")
    marker = (f"{PRODUCT_ID}\nversion={version}\nmanifestSha256={sha256_bytes(manifest_bytes)}\n").encode("ascii")
    return manifest_bytes, marker


def payload_members(version: str, members: Mapping[str, bytes]) -> dict[str, bytes]:
    staged = dict(validate_offline_members(members))
    manifest, _ = manifest_payload(version, staged)
    staged[INSTALLER_MANIFEST_NAME] = manifest
    return staged


def stage_members(stage_root: Path, members: Mapping[str, bytes]) -> None:
    for name, data in sorted(members.items()):
        relative = safe_member_path(name)
        target = stage_root.joinpath(*relative.parts)
        target.parent.mkdir(parents=True, exist_ok=True)
        target.write_bytes(data)


def nsis_literal(value: str) -> str:
    """Quote a static NSIS source path without allowing variable expansion."""
    return value.replace("$", "$$").replace('"', '$\\"')


def render_payload_include(stage_root: Path, members: Mapping[str, bytes]) -> str:
    """Generate exact installation and non-recursive removal statements."""
    ordered_names = sorted(members)
    directories: set[PurePosixPath] = set()
    for name in ordered_names:
        rel = safe_member_path(name)
        for depth in range(1, len(rel.parts)):
            directories.add(PurePosixPath(*rel.parts[:depth]))
    ordered_directories = sorted(directories, key=lambda item: (len(item.parts), item.as_posix()))
    install_lines = ["; generated by scripts/build-installer.py", "!macro AesInstallPayload"]
    current_dir: PurePosixPath | None = None
    for name in ordered_names:
        rel = safe_member_path(name)
        parent = rel.parent
        if parent != current_dir:
            destination = "$INSTDIR" if str(parent) == "." else "$INSTDIR\\" + "\\".join(parent.parts)
            install_lines.append(f'  SetOutPath "{destination}"')
            current_dir = parent
        source = stage_root.joinpath(*rel.parts)
        install_lines.append(f'  File /oname={rel.name} "{nsis_literal(str(source))}"')
    install_lines.append("!macroend")
    install_lines.append("")
    install_lines.append("!macro AesPreflightExistingFiles Callback")
    for name in ordered_names:
        rel = safe_member_path(name)
        install_lines.append('  Push "' + "\\".join(rel.parts) + '"')
        install_lines.append("  Call ${Callback}")
    install_lines.append("!macroend")
    install_lines.append("")
    install_lines.append("!macro AesValidateExistingPayload Callback")
    for rel in (*ordered_directories, *(safe_member_path(name) for name in ordered_names)):
        install_lines.append('  Push "' + "\\".join(rel.parts) + '"')
        install_lines.append("  Call ${Callback}")
    install_lines.append("!macroend")
    install_lines.append("")
    install_lines.append("!macro AesRemovePayload")
    for name in reversed(ordered_names):
        rel = safe_member_path(name)
        install_lines.append('  Delete "$INSTDIR\\' + "\\".join(rel.parts) + '"')
    for directory in reversed(ordered_directories):
        install_lines.append('  RMDir "$INSTDIR\\' + "\\".join(directory.parts) + '"')
    install_lines.append("!macroend")
    install_lines.append("")
    return "\n".join(install_lines)


def find_makensis(requested: Path | None) -> Path:
    if requested is not None:
        candidate = requested.expanduser().resolve()
        if candidate.is_file():
            return candidate
        raise FileNotFoundError(f"makensis.exe not found: {candidate}")
    found = shutil.which("makensis.exe") or shutil.which("makensis")
    if found:
        return Path(found).resolve()
    raise FileNotFoundError("makensis.exe was not found; provide --makensis PATH")


def build_installer(root: Path, output_dir: Path, resource_cache: Path, makensis: Path | None,
                    dry_run: bool = False) -> dict:
    version = read_version(root)
    # Match package.py: never put a stale controller binary in an installer
    # merely because an earlier build happened to leave one in bin/.
    subprocess.run([sys.executable, str(root / "scripts" / "build-picker.py")], check=True, cwd=root)
    subprocess.run([sys.executable, str(root / "scripts" / "build-desktop.py")], check=True, cwd=root)
    members = payload_members(version, collect_members(root, resource_cache))
    output_dir.mkdir(parents=True, exist_ok=True)
    target = output_dir / f"AppleEmojiSwitcher-Offline-Setup-{version}.exe"
    with tempfile.TemporaryDirectory(prefix="aes-offline-installer-") as temp_name:
        temp = Path(temp_name)
        stage = temp / "payload"
        stage.mkdir()
        stage_members(stage, members)
        include = temp / "payload.nsh"
        include.write_text(render_payload_include(stage, members), encoding="utf-8", newline="\n")
        if dry_run:
            return {"variant": "offline-setup", "archive": str(target), "files": len(members),
                    "resourceFiles": len([name for name in members if name.startswith("resources/")]),
                    "dryRun": True}
        compiler = find_makensis(makensis)
        temporary_output = temp / target.name
        script = root / "native" / "installer" / "AppleEmojiSwitcher.nsi"
        args = [str(compiler), "/OUTPUTCHARSET", "UTF8", f"/DVERSION={version}", f"/DVERSION4={version4(version)}",
                f"/DOUTPUT={temporary_output}", f"/DPAYLOAD_NSH={include}", str(script)]
        completed = subprocess.run(args, cwd=root, encoding="utf-8-sig", stdout=subprocess.PIPE, stderr=subprocess.STDOUT)
        if completed.returncode != 0:
            raise RuntimeError(f"makensis failed ({completed.returncode}):\n{completed.stdout}")
        if not temporary_output.is_file() or temporary_output.stat().st_size == 0:
            raise RuntimeError("makensis completed without creating the installer")
        target_tmp = output_dir / (target.name + ".tmp")
        shutil.copyfile(temporary_output, target_tmp)
        os.replace(target_tmp, target)
    checksum = sha256_bytes(target.read_bytes())
    target.with_suffix(".exe.sha256").write_text(f"{checksum}  {target.name}\n", encoding="ascii", newline="\n")
    return {"variant": "offline-setup", "archive": str(target), "files": len(members),
            "resourceFiles": len([name for name in members if name.startswith("resources/")]),
            "bytes": target.stat().st_size, "sha256": checksum}


def main() -> None:
    root = Path(__file__).resolve().parents[1]
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--resource-cache", type=Path,
                        default=Path(os.environ.get("LOCALAPPDATA", "")) / DEFAULT_CACHE_RELATIVE,
                        help="verified cache holding font/runtime/wheels/unicode resources")
    parser.add_argument("--output-dir", type=Path, default=root / "dist")
    parser.add_argument("--makensis", type=Path, help="path to Unicode makensis.exe (or use PATH)")
    parser.add_argument("--dry-run", action="store_true", help="validate and stage payload without invoking NSIS")
    args = parser.parse_args()
    result = build_installer(root, args.output_dir.resolve(), args.resource_cache.resolve(), args.makensis, args.dry_run)
    print(json.dumps(result, ensure_ascii=False))


if __name__ == "__main__":
    main()
