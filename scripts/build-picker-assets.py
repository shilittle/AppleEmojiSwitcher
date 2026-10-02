"""Build the deterministic, compressed asset archive used by the picker.

The checked-in picker data is the source of truth.  This builder verifies the
catalog, the preview report's SHA-256 values, and every source image before it
does any lossy palette conversion.  The source images are never rewritten.

The default output is ``.build/picker/picker-assets.zip``.  The optional
``--data-dir`` argument is intentionally useful for isolated validation
fixtures; normal builds should use the checked-in ``picker/data`` directory.
"""
from __future__ import annotations

import argparse
import hashlib
import io
import json
import os
from pathlib import Path
import re
import sys
import tempfile
import zipfile
import zlib

from PIL import Image, __version__ as PILLOW_VERSION


ROOT = Path(__file__).resolve().parents[1]
DEFAULT_DATA_DIR = ROOT / "picker" / "data"
DEFAULT_OUTPUT = ROOT / ".build" / "picker" / "picker-assets.zip"
EXPECTED_IMAGE_COUNT = 3963
ASSET_SCHEMA_VERSION = 1
IMAGE_COLORS = 256
IMAGE_QUANTIZE_METHOD = "FASTOCTREE"
IMAGE_DITHER = "NONE"
PNG_COMPRESS_LEVEL = 9
ZIP_COMPRESS_LEVEL = 9
MAX_SOURCE_IMAGE_BYTES = 4 * 1024 * 1024

ID_RE = re.compile(r"^[0-9A-F]+(?:-[0-9A-F]+)*$")
SHA256_RE = re.compile(r"^[0-9a-fA-F]{64}$")


class AssetError(ValueError):
    """Raised when a checked-in picker asset input is invalid."""


def sha256_bytes(data: bytes) -> str:
    return hashlib.sha256(data).hexdigest()


def sha256_file(path: Path) -> str:
    digest = hashlib.sha256()
    with path.open("rb") as stream:
        for chunk in iter(lambda: stream.read(1024 * 1024), b""):
            digest.update(chunk)
    return digest.hexdigest()


def read_required_bytes(path: Path, label: str) -> bytes:
    if not path.is_file():
        raise AssetError("找不到 " + label + "：" + str(path))
    try:
        return path.read_bytes()
    except OSError as exc:
        raise AssetError("无法读取 " + label + "：" + str(path) + "：" + str(exc)) from exc


def decode_utf8(data: bytes, label: str) -> str:
    if data.startswith(b"\xef\xbb\xbf"):
        raise AssetError(label + " 必须是无 BOM 的 UTF-8 文件")
    try:
        return data.decode("utf-8")
    except UnicodeDecodeError as exc:
        raise AssetError(label + " 不是有效的 UTF-8：" + str(exc)) from exc


def load_json(data: bytes, label: str) -> object:
    try:
        return json.loads(decode_utf8(data, label))
    except json.JSONDecodeError as exc:
        raise AssetError(label + " 不是有效的 JSON：" + str(exc)) from exc


def validate_id(value: object, label: str) -> str:
    if not isinstance(value, str) or not ID_RE.fullmatch(value):
        raise AssetError(label + " 含有无效 ID：" + repr(value))
    return value


def read_catalog(path: Path) -> tuple[bytes, list[tuple[str, str]]]:
    raw = read_required_bytes(path, "catalog.tsv")
    text = decode_utf8(raw, "catalog.tsv")
    rows: list[tuple[str, str]] = []
    seen: set[str] = set()
    lines = text.splitlines()
    for line_number, line in enumerate(lines, 1):
        if not line:
            raise AssetError("catalog.tsv 第 " + str(line_number) + " 行为空")
        fields = line.split("\t")
        if len(fields) != 8:
            raise AssetError("catalog.tsv 第 " + str(line_number) + " 行必须包含 8 列")
        identifier = validate_id(fields[0], "catalog.tsv 第 " + str(line_number) + " 行")
        if not fields[1]:
            raise AssetError("catalog.tsv 第 " + str(line_number) + " 行缺少 Unicode 序列")
        if identifier in seen:
            raise AssetError("catalog.tsv 存在重复 ID：" + identifier)
        seen.add(identifier)
        rows.append((identifier, fields[1]))
    if not rows:
        raise AssetError("catalog.tsv 没有可用条目")
    return raw, rows


def read_preview_report(path: Path) -> tuple[bytes, dict[str, dict[str, str]]]:
    raw = read_required_bytes(path, "preview-report.json")
    value = load_json(raw, "preview-report.json")
    if not isinstance(value, dict):
        raise AssetError("preview-report.json 顶层必须是对象")
    images = value.get("images")
    if not isinstance(images, list):
        raise AssetError("preview-report.json 缺少 images 数组")
    total = value.get("total")
    if total is not None and (not isinstance(total, int) or total != len(images)):
        raise AssetError("preview-report.json 的 total 与 images 数量不一致")
    result: dict[str, dict[str, str]] = {}
    for index, item in enumerate(images, 1):
        if not isinstance(item, dict):
            raise AssetError("preview-report.json 第 " + str(index) + " 个条目不是对象")
        identifier = validate_id(item.get("id"), "preview-report.json 第 " + str(index) + " 个条目")
        source = item.get("source")
        digest = item.get("sha256")
        if source not in {"apple", "noto", "system"}:
            raise AssetError("preview-report.json 的 source 无效：" + repr(source))
        if not isinstance(digest, str) or not SHA256_RE.fullmatch(digest):
            raise AssetError("preview-report.json 的 sha256 无效：" + identifier)
        if identifier in result:
            raise AssetError("preview-report.json 存在重复 ID：" + identifier)
        result[identifier] = {"source": source, "sha256": digest.lower()}
    if not result:
        raise AssetError("preview-report.json 没有图像条目")
    return raw, result


def validate_metadata(path: Path, label: str) -> bytes:
    raw = read_required_bytes(path, label)
    value = load_json(raw, label)
    if not isinstance(value, dict) or not isinstance(value.get("schemaVersion"), int):
        raise AssetError(label + " 缺少 schemaVersion")
    return raw


def validate_text_file(path: Path, label: str) -> bytes:
    raw = read_required_bytes(path, label)
    decode_utf8(raw, label)
    if not raw:
        raise AssetError(label + " 为空")
    return raw


def validate_image(path: Path, expected_sha256: str, decode_pixels: bool) -> str:
    actual = sha256_file(path)
    if actual != expected_sha256:
        raise AssetError(
            "图像 SHA-256 不匹配：" + path.name + "，实际 " + actual + "，期望 " + expected_sha256
        )
    if path.stat().st_size > MAX_SOURCE_IMAGE_BYTES:
        raise AssetError("源图像过大：" + path.name)
    if not decode_pixels:
        return actual
    try:
        with Image.open(path) as image:
            if image.size != (72, 72):
                raise AssetError("图像必须为 72x72：" + path.name)
            if getattr(image, "n_frames", 1) != 1:
                raise AssetError("图像不能是动画 PNG：" + path.name)
            image.load()
            # The source contract requires an alpha channel.  Do not convert
            # here: an RGB source must be rejected rather than silently
            # receiving an opaque synthetic alpha channel.
            if "A" not in image.getbands():
                raise AssetError("图像缺少透明度：" + path.name)
    except AssetError:
        raise
    except Exception as exc:
        raise AssetError("无法解码图像：" + path.name + "：" + str(exc)) from exc
    return actual


def validate_inputs(data_dir: Path, decode_pixels: bool = False) -> tuple[dict[str, bytes], list[tuple[str, Path, str]]]:
    data_dir = data_dir.resolve()
    if not data_dir.is_dir():
        raise AssetError("数据目录不存在：" + str(data_dir))
    catalog_raw, catalog_rows = read_catalog(data_dir / "catalog.tsv")
    preview_raw, preview = read_preview_report(data_dir / "preview-report.json")
    sources_raw = validate_metadata(data_dir / "sources.json", "sources.json")
    license_raw = validate_text_file(data_dir / "LICENSE.txt", "LICENSE.txt")
    noto_license_raw = validate_text_file(data_dir / "NOTO-LICENSE.txt", "NOTO-LICENSE.txt")

    catalog_ids = [item[0] for item in catalog_rows]
    catalog_set = set(catalog_ids)
    preview_set = set(preview)
    if catalog_set != preview_set:
        missing = sorted(catalog_set - preview_set)
        extra = sorted(preview_set - catalog_set)
        raise AssetError("catalog.tsv 与 preview-report.json ID 不一致：缺少=" + repr(missing[:5]) + "，多出=" + repr(extra[:5]))
    if len(catalog_rows) != EXPECTED_IMAGE_COUNT:
        raise AssetError("picker 资产数量为 " + str(len(catalog_rows)) + "，要求 " + str(EXPECTED_IMAGE_COUNT))

    image_dir = data_dir / "images"
    if not image_dir.is_dir():
        raise AssetError("找不到图像目录：" + str(image_dir))
    actual_pngs = sorted(image_dir.glob("*.png"), key=lambda path: path.name)
    actual_ids = []
    for path in actual_pngs:
        identifier = path.stem
        actual_ids.append(validate_id(identifier, "图像文件名"))
    if set(actual_ids) != catalog_set or len(actual_ids) != len(catalog_ids):
        missing = sorted(catalog_set - set(actual_ids))
        extra = sorted(set(actual_ids) - catalog_set)
        raise AssetError("catalog.tsv 与图像文件 ID 不一致：缺少=" + repr(missing[:5]) + "，多出=" + repr(extra[:5]))

    image_inputs: list[tuple[str, Path, str]] = []
    for identifier in catalog_ids:
        path = image_dir / (identifier + ".png")
        actual_sha256 = validate_image(path, preview[identifier]["sha256"], decode_pixels)
        image_inputs.append((identifier, path, actual_sha256))
    packaged = {
        "catalog.tsv": catalog_raw,
        "LICENSE.txt": license_raw,
        "NOTO-LICENSE.txt": noto_license_raw,
        "sources.json": sources_raw,
        "preview-report.json": preview_raw,
    }
    return packaged, image_inputs


def validate_image_pixels(image_inputs: list[tuple[str, Path, str]]) -> None:
    """Decode source images only after a cache miss requires a rebuild."""

    for _, path, _ in image_inputs:
        try:
            with Image.open(path) as image:
                if image.size != (72, 72):
                    raise AssetError("图像必须为 72x72：" + path.name)
                if getattr(image, "n_frames", 1) != 1:
                    raise AssetError("图像不能是动画 PNG：" + path.name)
                image.load()
                if "A" not in image.getbands():
                    raise AssetError("图像缺少透明度：" + path.name)
        except AssetError:
            raise
        except Exception as exc:
            raise AssetError("无法解码图像：" + path.name + "：" + str(exc)) from exc


def settings() -> dict[str, object]:
    return {
        "schemaVersion": ASSET_SCHEMA_VERSION,
        "imageQuantize": IMAGE_QUANTIZE_METHOD,
        "imageColors": IMAGE_COLORS,
        "imageDither": IMAGE_DITHER,
        "pngCompressLevel": PNG_COMPRESS_LEVEL,
        "zipCompressLevel": ZIP_COMPRESS_LEVEL,
        "pillow": PILLOW_VERSION,
        "python": sys.version.split()[0],
        "zlib": zlib.ZLIB_VERSION,
    }


def build_fingerprint(
    script_path: Path,
    packaged: dict[str, bytes],
    image_inputs: list[tuple[str, Path, str]],
) -> tuple[str, dict[str, str]]:
    inputs: dict[str, str] = {}
    for name in sorted(packaged):
        inputs[name] = sha256_bytes(packaged[name])
    for identifier, _, image_sha256 in image_inputs:
        inputs["images/" + identifier + ".png"] = image_sha256
    inputs["scripts/build-picker-assets.py"] = sha256_file(script_path)
    descriptor = {"settings": settings(), "inputs": inputs}
    fingerprint = sha256_bytes(json.dumps(descriptor, ensure_ascii=True, sort_keys=True, separators=(",", ":")).encode("ascii"))
    return fingerprint, inputs


def optimize_image(path: Path) -> bytes:
    # FASTOCTREE is the Pillow RGBA quantizer.  It keeps a palette-level alpha
    # table, so transparent edges remain transparent while the 72px canvas and
    # all image geometry stay unchanged.  Dithering is disabled for stable
    # small thumbnails and deterministic output.
    with Image.open(path) as image:
        rgba = image.convert("RGBA")
        indexed = rgba.quantize(
            colors=IMAGE_COLORS,
            method=Image.Quantize.FASTOCTREE,
            dither=Image.Dither.NONE,
        )
        output = io.BytesIO()
        indexed.save(output, format="PNG", optimize=True, compress_level=PNG_COMPRESS_LEVEL)
        return output.getvalue()


def zip_info(name: str) -> zipfile.ZipInfo:
    info = zipfile.ZipInfo(name, date_time=(1980, 1, 1, 0, 0, 0))
    info.compress_type = zipfile.ZIP_DEFLATED
    info.create_system = 0
    info.external_attr = 0
    info.flag_bits = 0x800  # UTF-8 filename flag.
    return info


def atomic_replace(path: Path, writer) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    temporary: Path | None = None
    try:
        descriptor, name = tempfile.mkstemp(prefix=path.name + ".", suffix=".partial", dir=str(path.parent))
        os.close(descriptor)
        temporary = Path(name)
        writer(temporary)
        os.replace(str(temporary), str(path))
        temporary = None
    finally:
        if temporary is not None:
            try:
                temporary.unlink()
            except OSError:
                pass


def sidecar_path(output: Path) -> Path:
    return output.with_name(output.name + ".build.json")


def load_cached(output: Path, sidecar: Path, fingerprint: str) -> dict[str, object] | None:
    if not output.is_file() or not sidecar.is_file():
        return None
    try:
        value = json.loads(sidecar.read_text(encoding="utf-8"))
        if not isinstance(value, dict):
            return None
        if value.get("fingerprint") != fingerprint:
            return None
        expected = value.get("sha256")
        if not isinstance(expected, str) or sha256_file(output) != expected:
            return None
        if not isinstance(value.get("bytes"), int) or value["bytes"] != output.stat().st_size:
            return None
        return value
    except (OSError, ValueError, KeyError, TypeError, AttributeError):
        return None


def build(output: Path, data_dir: Path) -> dict[str, object]:
    packaged, image_inputs = validate_inputs(data_dir)
    fingerprint, input_hashes = build_fingerprint(Path(__file__).resolve(), packaged, image_inputs)
    sidecar = sidecar_path(output)
    cached = load_cached(output, sidecar, fingerprint)
    if cached is not None:
        result = dict(cached)
        result["output"] = str(output)
        result["cached"] = True
        return result

    validate_image_pixels(image_inputs)
    original_image_bytes = sum(path.stat().st_size for _, path, _ in image_inputs)
    optimized_image_bytes = 0
    entry_count = 0

    def write_archive(path: Path) -> None:
        nonlocal optimized_image_bytes, entry_count
        with zipfile.ZipFile(
            str(path),
            mode="w",
            compression=zipfile.ZIP_DEFLATED,
            compresslevel=ZIP_COMPRESS_LEVEL,
            allowZip64=False,
        ) as archive:
            for name in ("catalog.tsv", "LICENSE.txt", "NOTO-LICENSE.txt", "sources.json"):
                archive.writestr(zip_info(name), packaged[name], compress_type=zipfile.ZIP_DEFLATED, compresslevel=ZIP_COMPRESS_LEVEL)
                entry_count += 1
            for identifier, source, _ in image_inputs:
                data = optimize_image(source)
                optimized_image_bytes += len(data)
                archive.writestr(
                    zip_info("images/" + identifier + ".png"),
                    data,
                    compress_type=zipfile.ZIP_DEFLATED,
                    compresslevel=ZIP_COMPRESS_LEVEL,
                )
                entry_count += 1

    atomic_replace(output, write_archive)
    result = {
        "schemaVersion": ASSET_SCHEMA_VERSION,
        "fingerprint": fingerprint,
        "sha256": sha256_file(output),
        "bytes": output.stat().st_size,
        "output": str(output),
        "cached": False,
        "entries": entry_count,
        "images": len(image_inputs),
        "originalImageBytes": original_image_bytes,
        "optimizedImageBytes": optimized_image_bytes,
        "quality": {
            "mode": "P",
            "colors": IMAGE_COLORS,
            "quantizer": IMAGE_QUANTIZE_METHOD,
            "dither": IMAGE_DITHER,
            "alpha": "palette transparency retained; RGB/alpha quantization is not pixel-lossless",
        },
        "settings": settings(),
        "inputCount": len(input_hashes),
    }

    sidecar_data = (json.dumps(result, ensure_ascii=False, indent=2, sort_keys=True) + "\n").encode("utf-8")
    atomic_replace(sidecar, lambda path: path.write_bytes(sidecar_data))
    return result


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--output", type=Path, default=DEFAULT_OUTPUT, help="output ZIP path")
    parser.add_argument("--data-dir", type=Path, default=DEFAULT_DATA_DIR, help="picker data directory")
    args = parser.parse_args(argv)
    try:
        result = build(args.output.resolve(), args.data_dir.resolve())
    except (AssetError, OSError, RuntimeError, ValueError, zipfile.BadZipFile) as exc:
        print("build-picker-assets: " + str(exc), file=sys.stderr)
        return 1
    print(json.dumps(result, ensure_ascii=False, sort_keys=True))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
