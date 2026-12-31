#!/usr/bin/env python3
"""Generate a content-defined-chunk incremental delta zip between two .app bundles.

Delta archive layout:
  delta.json
  patches/<n>.bin

Patch binary format consumed by Swift DeltaPatcher:
  magic b"GLDP" | uint32 little-endian op count | ops...
  op copy:    type=0 + uint64 oldOffset + uint64 length
  op literal: type=1 + uint64 length + raw bytes
"""
from __future__ import annotations

import argparse
import hashlib
import json
import os
import plistlib
import struct
import zipfile
from pathlib import Path
from typing import Dict, List, Tuple

MAGIC = b"GLDP"
MIN_CHUNK = 1024
MAX_CHUNK = 16384
AVG_MASK = (1 << 12) - 1   # average chunk about 4 KiB


def _build_gear() -> List[int]:
    table = []
    x = 0x9E3779B97F4A7C15
    mask = (1 << 64) - 1
    for _ in range(256):
        x = (x * 6364136223846793005 + 1442695040888963407) & mask
        table.append(x)
    return table


GEAR = _build_gear()


def chunks(data: bytes):
    """Split bytes into deterministic content-defined chunks."""
    n = len(data)
    if n == 0:
        return
    if n <= MIN_CHUNK:
        yield data
        return
    start = 0
    h = 0
    mask = (1 << 64) - 1
    for i, b in enumerate(data):
        h = ((h << 1) + GEAR[b]) & mask
        length = i + 1 - start
        if length >= MIN_CHUNK and ((h & AVG_MASK) == 0 or length >= MAX_CHUNK):
            yield data[start:i + 1]
            start = i + 1
            h = 0
    if start < n:
        yield data[start:]


def _merge_ops(ops: List[Tuple]) -> List[Tuple]:
    merged: List[Tuple] = []
    for op in ops:
        if (op[0] == "copy" and merged and merged[-1][0] == "copy"
                and merged[-1][1] + merged[-1][2] == op[1]):
            prev = merged[-1]
            merged[-1] = ("copy", prev[1], prev[2] + op[2])
        else:
            merged.append(op)
    return merged


def binary_delta(old: bytes, new: bytes) -> bytes:
    # Index old content-defined chunks by (length, sha256) -> old file offsets.
    offsets: Dict[Tuple[int, bytes], List[int]] = {}
    off = 0
    for chunk in chunks(old):
        key = (len(chunk), hashlib.sha256(chunk).digest())
        offsets.setdefault(key, []).append(off)
        off += len(chunk)

    ops: List[Tuple] = []
    for chunk in chunks(new):
        key = (len(chunk), hashlib.sha256(chunk).digest())
        match = None
        for candidate in offsets.get(key, []):
            if old[candidate:candidate + len(chunk)] == chunk:
                match = candidate
                break
        if match is not None:
            ops.append(("copy", match, len(chunk)))
        else:
            ops.append(("literal", chunk))
    ops = _merge_ops(ops)
    out = bytearray(MAGIC)
    out += struct.pack("<I", len(ops))
    for op in ops:
        if op[0] == "copy":
            out += b"\x00" + struct.pack("<QQ", op[1], op[2])
        else:
            data = op[1]
            out += b"\x01" + struct.pack("<Q", len(data)) + data
    return bytes(out)


def _is_special(name: str) -> bool:
    return name == ".DS_Store" or name.startswith("._")


def walk_bundle(app: Path) -> Dict[str, Tuple[int, str, int]]:
    """Return relative path -> (mode, sha256 hex, size) for regular files."""
    result: Dict[str, Tuple[int, str, int]] = {}
    root = app.resolve()
    for dirpath, dirnames, filenames in os.walk(root, followlinks=False):
        dirnames[:] = [d for d in dirnames if not _is_special(d) and not os.path.islink(os.path.join(dirpath, d))]
        for name in filenames:
            if _is_special(name):
                continue
            full = Path(dirpath) / name
            if full.is_symlink() or not full.is_file():
                continue
            st = full.stat()
            data = full.read_bytes()
            rel = full.relative_to(root).as_posix()
            result[rel] = (st.st_mode & 0o777, hashlib.sha256(data).hexdigest(), len(data))
    return result


def read_info(app: Path) -> dict:
    with open(app / "Contents" / "Info.plist", "rb") as f:
        return plistlib.load(f)


def make_delta(old_app: Path, new_app: Path, out_dir: Path,
               bundle_identifier: str | None = None) -> Path:
    """Create delta zip in out_dir; returns zip path. Reads versions from bundle Info.plist."""
    old_app = Path(old_app).resolve()
    new_app = Path(new_app).resolve()
    old_info = read_info(old_app)
    new_info = read_info(new_app)
    bundle_id = bundle_identifier or str(new_info.get("CFBundleIdentifier", ""))
    if str(old_info.get("CFBundleIdentifier", "")) != bundle_id:
        raise SystemExit("old bundle identifier differs from new bundle")
    from_version = str(old_info.get("CFBundleShortVersionString", "?"))
    from_build = int(str(old_info.get("CFBundleVersion", "0")))
    to_version = str(new_info.get("CFBundleShortVersionString", "?"))
    to_build = int(str(new_info.get("CFBundleVersion", "0")))
    if from_build == to_build and from_version == to_version:
        raise SystemExit("old and new bundles have the same version/build")

    old_files = walk_bundle(old_app)
    new_files = walk_bundle(new_app)
    out_dir = Path(out_dir)
    patches_dir = out_dir / "patches"
    out_dir.mkdir(parents=True, exist_ok=True)
    patches_dir.mkdir(parents=True, exist_ok=True)

    files_meta = []
    deletes = sorted(set(old_files) - set(new_files))
    patch_index = 0
    for rel in sorted(new_files):
        new_mode, new_sha, new_size = new_files[rel]
        old_entry = old_files.get(rel)
        if old_entry is not None and old_entry[0] == new_mode and old_entry[1] == new_sha:
            continue
        old_bytes = (old_app / rel).read_bytes() if old_entry is not None else b""
        new_bytes = (new_app / rel).read_bytes()
        patch = binary_delta(old_bytes, new_bytes)
        patch_rel = f"patches/{patch_index}.bin"
        (out_dir / patch_rel).write_bytes(patch)
        patch_index += 1
        files_meta.append({"path": rel, "patch": patch_rel, "mode": new_mode})

    outputs = [
        {"path": rel, "sha256": meta[1], "size": meta[2], "mode": meta[0]}
        for rel, meta in sorted(new_files.items())
    ]
    delta_json = {
        "schema": 1,
        "app": "gupiao",
        "bundleIdentifier": bundle_id,
        "fromVersion": from_version,
        "fromBuild": from_build,
        "toVersion": to_version,
        "toBuild": to_build,
        "files": files_meta,
        "deletes": deletes,
        "outputs": outputs,
    }
    (out_dir / "delta.json").write_text(json.dumps(delta_json, ensure_ascii=False, indent=2), encoding="utf-8")

    zip_path = out_dir.parent / f"delta-{from_version}-build{from_build}-to-{to_version}-build{to_build}.zip"
    with zipfile.ZipFile(zip_path, "w", zipfile.ZIP_DEFLATED, compresslevel=9) as zf:
        zf.write(out_dir / "delta.json", "delta.json")
        for i in range(patch_index):
            rel = f"patches/{i}.bin"
            zf.write(out_dir / rel, rel)
    return zip_path


def main() -> None:
    ap = argparse.ArgumentParser(description="Generate incremental delta between two .app bundles")
    ap.add_argument("old_app", type=Path)
    ap.add_argument("new_app", type=Path)
    ap.add_argument("out_dir", type=Path, help="working dir for delta.json/patches (zip is written alongside out_dir)")
    args = ap.parse_args()
    zip_path = make_delta(args.old_app, args.new_app, args.out_dir)
    print(zip_path)


if __name__ == "__main__":
    main()
