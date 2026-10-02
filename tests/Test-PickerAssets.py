"""Validate the deterministic picker asset archive and framework loader."""
from __future__ import annotations

import hashlib
import io
import json
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import zipfile

from PIL import Image, ImageChops


ROOT = Path(__file__).resolve().parents[1]
DATA = ROOT / "picker" / "data"
BUILDER = ROOT / "scripts" / "build-picker-assets.py"
IMAGE_COUNT = 3963


def digest_bytes(value: bytes) -> str:
    return hashlib.sha256(value).hexdigest()


def digest(path: Path) -> str:
    return digest_bytes(path.read_bytes())


def run_builder(output: Path, data_dir: Path = DATA) -> dict:
    process = subprocess.run(
        [sys.executable, str(BUILDER), "--data-dir", str(data_dir), "--output", str(output)],
        cwd=str(ROOT),
        text=True,
        capture_output=True,
    )
    if process.returncode != 0:
        raise AssertionError("asset builder failed:\n" + process.stderr)
    try:
        return json.loads(process.stdout)
    except json.JSONDecodeError as exc:
        raise AssertionError("asset builder did not return JSON: " + process.stdout[:500]) from exc


def assert_true(condition: bool, message: str) -> None:
    if not condition:
        raise AssertionError(message)


def image_ids() -> list[str]:
    rows = (DATA / "catalog.tsv").read_text(encoding="utf-8").splitlines()
    ids = [row.split("\t", 1)[0] for row in rows]
    assert_true(len(ids) == IMAGE_COUNT, "catalog image count")
    assert_true(len(set(ids)) == IMAGE_COUNT, "catalog IDs are unique")
    return ids


def quality_check(archive: zipfile.ZipFile, ids: list[str]) -> None:
    sample = [ids[0], ids[len(ids) // 2], ids[-1]]
    sample.append(max(ids, key=lambda identifier: (DATA / "images" / (identifier + ".png")).stat().st_size))
    for identifier in dict.fromkeys(sample):
        source_path = DATA / "images" / (identifier + ".png")
        with Image.open(source_path) as original, Image.open(io.BytesIO(archive.read("images/" + identifier + ".png"))) as packed:
            assert_true(packed.size == (72, 72), "packed image dimensions: " + identifier)
            assert_true(packed.mode == "P", "packed image palette mode: " + identifier)
            original_rgba = original.convert("RGBA")
            packed_rgba = packed.convert("RGBA")
            alpha = packed_rgba.getchannel("A")
            assert_true(alpha.getextrema()[0] == 0, "packed transparency disappeared: " + identifier)
            backgrounds = [(255, 255, 255, 255), (0, 0, 0, 255)]
            for background in backgrounds:
                left = Image.new("RGBA", (72, 72), background)
                right = Image.new("RGBA", (72, 72), background)
                left.alpha_composite(original_rgba)
                right.alpha_composite(packed_rgba)
                difference = ImageChops.difference(left.convert("RGB"), right.convert("RGB"))
                values = list(difference.getdata())
                max_error = max(max(pixel) for pixel in values)
                rms = (sum(sum(component * component for component in pixel) for pixel in values) / (len(values) * 3)) ** 0.5
                assert_true(max_error <= 80 and rms <= 20, "palette quality regression: " + identifier)


def compile_loader(output: Path, archive: Path | None, data_root: Path) -> None:
    compiler = Path(os.environ.get("SystemRoot", r"C:\Windows")) / "Microsoft.NET" / "Framework64" / "v4.0.30319" / "csc.exe"
    if not compiler.is_file():
        compiler = compiler.parent.parent / "Framework" / "v4.0.30319" / "csc.exe"
    if not compiler.is_file():
        print("SKIP C# loader smoke: framework csc.exe is unavailable")
        return
    exe = output.with_suffix(".exe")
    arguments = [
        str(compiler),
        "/nologo",
        "/target:exe",
        "/langversion:5",
        "/r:System.Drawing.dll",
        "/r:System.IO.Compression.dll",
        "/out:" + str(exe),
        str(ROOT / "native" / "picker" / "PickerAssets.cs"),
        str(ROOT / "tests" / "PickerAssetTests.cs"),
    ]
    if archive is not None:
        arguments.append("/resource:" + str(archive) + ",AesPicker.Assets")
    result = subprocess.run(arguments, cwd=str(ROOT), text=True, capture_output=True)
    if result.returncode != 0:
        raise AssertionError("C# loader compile failed:\n" + result.stdout + result.stderr)
    result = subprocess.run([str(exe), str(data_root), "1F600"], cwd=str(ROOT), text=True, capture_output=True)
    if result.returncode != 0:
        raise AssertionError("C# loader smoke failed:\n" + result.stdout + result.stderr)


def main() -> int:
    ids = image_ids()
    tracked = [DATA / "catalog.tsv", DATA / "preview-report.json", DATA / "sources.json", DATA / "LICENSE.txt", DATA / "NOTO-LICENSE.txt"]
    before = {str(path): digest(path) for path in tracked}
    before.update({str(path): digest(path) for path in sorted((DATA / "images").glob("*.png"))})

    with tempfile.TemporaryDirectory(prefix="AesPickerAssets-") as temporary:
        temp_root = Path(temporary)
        first = temp_root / "picker-assets.zip"
        result = run_builder(first)
        assert_true(not result["cached"], "first asset build unexpectedly used cache")
        assert_true(result["images"] == IMAGE_COUNT, "built image count")
        assert_true(result["bytes"] < 12 * 1024 * 1024, "asset ZIP exceeds 12 MiB")

        with zipfile.ZipFile(first, "r") as archive:
            assert_true(archive.testzip() is None, "asset ZIP CRC check")
            names = archive.namelist()
            expected = ["catalog.tsv", "LICENSE.txt", "NOTO-LICENSE.txt", "sources.json"]
            expected.extend("images/" + identifier + ".png" for identifier in ids)
            assert_true(names == expected, "asset ZIP entry order and ID set")
            assert_true(archive.read("catalog.tsv") == (DATA / "catalog.tsv").read_bytes(), "catalog bytes changed")
            assert_true(archive.read("sources.json") == (DATA / "sources.json").read_bytes(), "sources metadata changed")
            assert_true(archive.read("LICENSE.txt") == (DATA / "LICENSE.txt").read_bytes(), "Unicode license changed")
            assert_true(archive.read("NOTO-LICENSE.txt") == (DATA / "NOTO-LICENSE.txt").read_bytes(), "Noto license changed")
            quality_check(archive, ids)
            for identifier in ids:
                with Image.open(io.BytesIO(archive.read("images/" + identifier + ".png"))) as image:
                    assert_true(image.size == (72, 72), "all packed image dimensions: " + identifier)

        # A fresh output path exercises deterministic generation rather than
        # only the sidecar cache.
        second = temp_root / "picker-assets-copy.zip"
        second_result = run_builder(second)
        assert_true(second_result["sha256"] == result["sha256"], "fresh archive is not deterministic")
        assert_true(first.read_bytes() == second.read_bytes(), "fresh archive bytes differ")

        cached_result = run_builder(first)
        assert_true(cached_result["cached"], "verified archive did not use cache")
        original_archive = first.read_bytes()
        corrupted = bytearray(original_archive)
        corrupted[len(corrupted) // 2] ^= 0x01
        first.write_bytes(bytes(corrupted))
        rebuilt = run_builder(first)
        assert_true(not rebuilt["cached"], "corrupt archive was accepted from cache")
        assert_true(first.read_bytes() == original_archive, "corrupt archive was not rebuilt deterministically")

        # The checked source report is authoritative; a changed image hash is
        # rejected before any output is replaced.
        invalid_data = temp_root / "invalid-data"
        shutil.copytree(DATA, invalid_data)
        report_path = invalid_data / "preview-report.json"
        report = json.loads(report_path.read_text(encoding="utf-8"))
        report["images"][0]["sha256"] = "0" * 64
        report_path.write_text(json.dumps(report, ensure_ascii=False, indent=2) + "\n", encoding="utf-8", newline="\n")
        invalid_output = temp_root / "invalid.zip"
        invalid_process = subprocess.run(
            [sys.executable, str(BUILDER), "--data-dir", str(invalid_data), "--output", str(invalid_output)],
            cwd=str(ROOT),
            text=True,
            capture_output=True,
        )
        assert_true(invalid_process.returncode != 0, "invalid source hash was accepted")
        assert_true(not invalid_output.exists(), "invalid input left an output archive")

        compile_loader(temp_root / "embedded-loader", first, DATA)
        compile_loader(temp_root / "legacy-loader", None, DATA)

    after = {str(path): digest(path) for path in tracked}
    after.update({str(path): digest(path) for path in sorted((DATA / "images").glob("*.png"))})
    assert_true(before == after, "source picker assets were modified")
    print("PASS picker assets: 3,963 validated IDs, deterministic ZIP/cache rebuild, source-hash rejection, palette quality/transparency, and C# loader smoke.")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
