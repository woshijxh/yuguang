#!/usr/bin/env python3
"""Build + package Glimpse (gupiao.app) for release, including online-update assets.

Outputs in dist/:
  Glimpse-<version>-build<build>.zip     full update / manual download
  Glimpse-<version>.dmg                  drag-to-Applications installer (optional)
  delta-<from>-build<from>-to-<to>-build<to>.zip   incremental update (when --previous given)
  update.json                            online update manifest (relative URLs)
  SHA256SUMS.txt
"""
from __future__ import annotations

import argparse
import hashlib
import json
import os
import plistlib
import shutil
import subprocess
import sys
import tempfile
from datetime import datetime, timezone
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
from make_delta import make_delta  # noqa: E402

ROOT = Path(__file__).resolve().parent.parent
APP = ROOT / "gupiao.app"


def run(cmd, cwd=None, check=True):
    print("+", " ".join(str(c) for c in cmd))
    return subprocess.run([str(c) for c in cmd], cwd=cwd, check=check)


def sha256_file(path: Path) -> str:
    h = hashlib.sha256()
    with open(path, "rb") as f:
        for block in iter(lambda: f.read(1 << 20), b""):
            h.update(block)
    return h.hexdigest()


def read_info(app: Path) -> dict:
    with open(app / "Contents" / "Info.plist", "rb") as f:
        return plistlib.load(f)


def find_app(root: Path) -> Path | None:
    direct = [p for p in root.iterdir() if p.is_dir() and p.suffix == ".app"]
    if direct:
        return direct[0]
    for p in root.rglob("*.app"):
        if p.is_dir():
            return p
    return None


def ditto_zip(src_parent: Path, name: str, dst: Path):
    if dst.exists():
        dst.unlink()
    run(["/usr/bin/ditto", "-c", "-k", "--sequesterRsrc", "--keepParent", name, dst], cwd=src_parent)


def make_dmg(app: Path, version: str, dst: Path):
    work = Path(tempfile.mkdtemp(prefix="glimpse-dmg-"))
    try:
        root = work / "root"
        root.mkdir()
        run(["/usr/bin/ditto", app, root / app.name])
        os.symlink("/Applications", root / "Applications")
        if dst.exists():
            dst.unlink()
        # macOS 26 起 hdiutil create 已标记弃用；优先尝试新命令，失败再回退旧 hdiutil。
        attempts = [
            ["/usr/sbin/diskutil", "image", "create", "from", "--format", "UDZO",
             "--volumeName", f"Glimpse {version}", root, dst],
            ["/usr/bin/hdiutil", "create", "-volname", f"余光 Glimpse {version}",
             "-srcfolder", root, "-ov", "-format", "UDZO", dst],
        ]
        ok = False
        for cmd in attempts:
            print("+", " ".join(str(c) for c in cmd))
            try:
                res = subprocess.run([str(c) for c in cmd])
            except FileNotFoundError:
                continue
            if res.returncode == 0 and dst.exists():
                ok = True
                break
            try:
                dst.unlink()
            except FileNotFoundError:
                pass
        if not ok:
            print("WARNING: DMG creation is unavailable in this environment; continuing without a .dmg")
    finally:
        shutil.rmtree(work, ignore_errors=True)


def resolve_previous(path: Path, temp_root: Path) -> Path:
    path = path.resolve()
    if path.is_dir() and path.suffix == ".app":
        return path
    if path.is_file() and path.suffix.lower() == ".zip":
        extract = temp_root / f"prev-{path.stem}"
        extract.mkdir(parents=True, exist_ok=True)
        run(["/usr/bin/ditto", "-x", "-k", path, extract])
        app = find_app(extract)
        if app is None:
            raise SystemExit(f"previous zip has no .app: {path}")
        return app
    raise SystemExit(f"--previous must be a .app directory or a zip containing one: {path}")


def main() -> None:
    ap = argparse.ArgumentParser(description="Build and package Glimpse with update manifest")
    ap.add_argument("--previous", action="append", default=[], type=Path,
                    help="previous .app or zip; repeat to emit deltas from multiple old versions")
    ap.add_argument("--notes", default="", help="release notes shown in update UI")
    ap.add_argument("--out", default="dist", type=Path, help="output directory (default: dist)")
    ap.add_argument("--skip-build", action="store_true", help="use existing gupiao.app without running build.sh")
    ap.add_argument("--no-dmg", action="store_true", help="do not create the .dmg installer")
    args = ap.parse_args()

    os.chdir(ROOT)
    if not args.skip_build:
        run([str(ROOT / "build.sh")])
    if not APP.is_dir():
        raise SystemExit("gupiao.app not found; run ./build.sh first")

    info = read_info(APP)
    version = str(info.get("CFBundleShortVersionString", ""))
    build = int(str(info.get("CFBundleVersion", "0")))
    bundle_id = str(info.get("CFBundleIdentifier", ""))
    if not version or build <= 0:
        raise SystemExit("Info.plist must contain CFBundleShortVersionString and positive CFBundleVersion")

    dist = (ROOT / args.out).resolve() if not args.out.is_absolute() else args.out
    dist.mkdir(parents=True, exist_ok=True)

    full_name = f"Glimpse-{version}-build{build}.zip"
    full_zip = dist / full_name
    ditto_zip(ROOT, APP.name, full_zip)
    full_sha = sha256_file(full_zip)
    full_size = full_zip.stat().st_size
    print(f"full package: {full_zip} ({full_size} bytes, sha256 {full_sha[:16]}…)")

    if not args.no_dmg:
        dmg = dist / f"Glimpse-{version}.dmg"
        make_dmg(APP, version, dmg)
        if dmg.exists():
            print(f"dmg installer: {dmg}")
        else:
            print("dmg installer: skipped (not supported by this environment)")

    temp_root = Path(tempfile.mkdtemp(prefix="glimpse-release-"))
    deltas_manifest = []
    try:
        seen_sources = set()
        for prev in args.previous:
            old_app = resolve_previous(prev, temp_root)
            old_info = read_info(old_app)
            old_ver = str(old_info.get("CFBundleShortVersionString", ""))
            old_build = int(str(old_info.get("CFBundleVersion", "0")))
            key = (old_ver, old_build)
            if key in seen_sources:
                continue
            seen_sources.add(key)
            if str(old_info.get("CFBundleIdentifier", "")) != bundle_id:
                raise SystemExit(f"previous bundle id mismatch: {prev}")
            if old_build == build and old_ver == version:
                print(f"skip delta: previous {prev} has same version/build")
                continue
            work = temp_root / f"delta-{old_ver}-{old_build}"
            work.mkdir(parents=True, exist_ok=True)
            delta_zip = make_delta(old_app, APP, work, bundle_id)
            dst = dist / delta_zip.name
            if dst.exists():
                dst.unlink()
            shutil.move(str(delta_zip), str(dst))
            d_sha = sha256_file(dst)
            d_size = dst.stat().st_size
            deltas_manifest.append({
                "fromVersion": old_ver,
                "fromBuild": old_build,
                "toVersion": version,
                "toBuild": build,
                "url": dst.name,
                "size": d_size,
                "sha256": d_sha,
            })
            print(f"delta package: {dst} ({d_size} bytes, sha256 {d_sha[:16]}…)")
    finally:
        shutil.rmtree(temp_root, ignore_errors=True)

    manifest = {
        "schema": 1,
        "app": "gupiao",
        "latest": {
            "version": version,
            "build": build,
            "publishedAt": datetime.now(timezone.utc).isoformat(timespec="seconds"),
            "notes": args.notes,
            "url": full_name,
            "size": full_size,
            "sha256": full_sha,
        },
        "deltas": deltas_manifest,
    }
    update_json = dist / "update.json"
    update_json.write_text(json.dumps(manifest, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")
    print(f"update manifest: {update_json}")

    # checksum table for all release files
    sums = []
    for p in sorted(dist.iterdir()):
        if p.is_file() and p.name != "SHA256SUMS.txt":
            sums.append(f"{sha256_file(p)}  {p.name}")
    (dist / "SHA256SUMS.txt").write_text("\n".join(sums) + "\n", encoding="utf-8")
    print(f"checksums: {dist / 'SHA256SUMS.txt'}")


if __name__ == "__main__":
    main()
