#!/usr/bin/env python3
#
#  pack_assets.py
#  Mirage Wallpaper
#
#  Created on 2026/12/18.
#  Copyright © 2026 王孝慈. All rights reserved.
#

import ctypes
from pathlib import Path
import shutil
import struct
import sys

sys.dont_write_bytecode = True

COMPRESSION_LZFSE = 0x801
MPAK_MAGIC = b"MPAK0001"


def load_compression():
    lib = ctypes.CDLL("/usr/lib/libcompression.dylib")
    lib.compression_encode_buffer.argtypes = [
        ctypes.c_void_p, ctypes.c_size_t,
        ctypes.c_void_p, ctypes.c_size_t,
        ctypes.c_void_p, ctypes.c_int,
    ]
    lib.compression_encode_buffer.restype = ctypes.c_size_t
    return lib


def pack_staged_assets(staged_dir: Path, source_assets: Path):
    root = staged_dir.absolute()
    source = source_assets.resolve()
    if root.resolve() != root or root == source or source in root.parents:
        raise SystemExit("Refusing to pack source assets or a symlink path")
    if root.parts[-3:] != ("Contents", "Resources", "assets") or root.parents[2].suffix != ".app":
        raise SystemExit("Only staged .app/Contents/Resources/assets may be packed")
    if not root.is_dir() or not (root.parents[1] / "Info.plist").is_file():
        raise SystemExit("Staged app is incomplete")
    if any(p.is_symlink() for p in root.rglob("*")):
        raise SystemExit("Symlinks are not allowed in staged assets")

    mpak_path = root / "assets.mpak"
    if mpak_path.exists():
        mpak_path.unlink()

    files = sorted(
        p for p in root.rglob("*")
        if p.is_file() and p.name != ".DS_Store" and p != mpak_path
    )
    if not files:
        raise SystemExit("No files found in staged assets")

    lib = load_compression()
    records = []
    raw_total = 0
    stored_total = 0
    for path in files:
        rel = "/" + path.relative_to(root).as_posix()
        rel_bytes = rel.encode("utf-8")
        raw = path.read_bytes()
        raw_len = len(raw)
        raw_total += raw_len
        flags = 0
        payload = raw
        if raw_len > 32:
            capacity = raw_len + 4096
            buf = ctypes.create_string_buffer(capacity)
            written = lib.compression_encode_buffer(buf, capacity, raw, raw_len, None, COMPRESSION_LZFSE)
            if 0 < written < raw_len:
                payload = buf.raw[:written]
                flags = 1
        stored_total += len(payload)
        records.append((rel_bytes, payload, raw_len, flags))

    header_size = 16
    for rel_bytes, _, _, _ in records:
        header_size += 4 + len(rel_bytes) + 8 + 4 + 4 + 4

    with mpak_path.open("wb") as out:
        out.write(MPAK_MAGIC)
        out.write(struct.pack("<II", len(records), 0))
        offset = header_size
        for rel_bytes, payload, raw_len, flags in records:
            out.write(struct.pack("<I", len(rel_bytes)))
            out.write(rel_bytes)
            out.write(struct.pack("<QIII", offset, len(payload), raw_len, flags))
            offset += len(payload)
        for _, payload, _, _ in records:
            out.write(payload)

    for child in list(root.iterdir()):
        if child.name in ("assets.mpak", "zcompat"):
            continue
        if child.is_dir():
            shutil.rmtree(child)
        else:
            child.unlink()

    mpak_size = mpak_path.stat().st_size
    print(
        f"Packed {len(records)} assets into assets.mpak: "
        f"{raw_total / 1048576:.2f} MiB -> {mpak_size / 1048576:.2f} MiB "
        f"(saved {(raw_total - mpak_size) / 1048576:.2f} MiB)"
    )


if __name__ == "__main__":
    if len(sys.argv) != 2:
        raise SystemExit("Usage: pack_assets.py <staged-app-assets>")
    repo_root = Path(__file__).resolve().parents[2]
    pack_staged_assets(Path(sys.argv[1]), repo_root / "assets")
