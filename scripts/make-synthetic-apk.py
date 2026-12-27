#!/usr/bin/env python3
"""Generate a minimal spec-valid synthetic APK (ZIP + valid classes.dex) for macOS VM testing."""
import argparse
import hashlib
import struct
import sys
import zipfile
import zlib
from pathlib import Path

REQUIRED_DESCRIPTORS = [
    "Lcom/example/kiosklauncher/LauncherActivity;",
    "Lcom/example/webkiosk/KioskDeviceAdminReceiver;",
    "Lcom/example/webkiosk/MainActivity;",
]


def uleb128(value: int) -> bytes:
    out = bytearray()
    while True:
        byte = value & 0x7F
        value >>= 7
        if value:
            out.append(byte | 0x80)
        else:
            out.append(byte)
            return bytes(out)


def build_minimal_dex(descriptors: list[str]) -> bytes:
    ordered = sorted(descriptors)
    count = len(ordered)
    header_size = 112
    string_ids_off = header_size
    type_ids_off = string_ids_off + count * 4
    class_defs_off = type_ids_off + count * 4
    data_off = class_defs_off + count * 32

    string_offsets = []
    string_pool = bytearray()
    for desc in ordered:
        encoded = desc.encode("ascii")
        string_offsets.append(data_off + len(string_pool))
        string_pool.extend(uleb128(len(encoded)))
        string_pool.extend(encoded)
        string_pool.append(0)

    total_size = data_off + len(string_pool)
    header = bytearray(header_size)
    header[0:8] = b"dex\n035\x00"
    struct.pack_into("<I", header, 32, total_size)      # file_size
    struct.pack_into("<I", header, 36, header_size)     # header_size
    struct.pack_into("<I", header, 40, 0x12345678)      # endian_tag
    struct.pack_into("<I", header, 56, count)           # string_ids_size
    struct.pack_into("<I", header, 60, string_ids_off)  # string_ids_off
    struct.pack_into("<I", header, 64, count)           # type_ids_size
    struct.pack_into("<I", header, 68, type_ids_off)    # type_ids_off
    struct.pack_into("<I", header, 96, count)           # class_defs_size
    struct.pack_into("<I", header, 100, class_defs_off) # class_defs_off
    struct.pack_into("<I", header, 104, len(string_pool))
    struct.pack_into("<I", header, 108, data_off)

    body = bytearray()
    for off in string_offsets:
        body.extend(struct.pack("<I", off))
    for idx in range(count):
        body.extend(struct.pack("<I", idx))
    for idx in range(count):
        body.extend(struct.pack("<IIIIIIII", idx, 1, 0xFFFFFFFF, 0, 0xFFFFFFFF, 0, 0, 0))
    body.extend(string_pool)

    dex = bytearray(header) + body
    # Fill valid DEX SHA-1 signature (bytes 12..32) and Adler-32 checksum (bytes 8..12)
    dex[12:32] = hashlib.sha1(dex[32:]).digest()
    struct.pack_into("<I", dex, 8, zlib.adler32(dex[12:]) & 0xFFFFFFFF)
    return bytes(dex)


def create_synthetic_apk(output_path: Path) -> str:
    output_path.parent.mkdir(parents=True, exist_ok=True)
    dex_bytes = build_minimal_dex(REQUIRED_DESCRIPTORS)
    with zipfile.ZipFile(output_path, "w", compression=zipfile.ZIP_STORED) as zf:
        zf.writestr("AndroidManifest.xml", b"SYNTHETIC_ANDROID_MANIFEST_FOR_MACOS_VM_TEST")
        zf.writestr("classes.dex", dex_bytes)
    return hashlib.sha256(output_path.read_bytes()).hexdigest()


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--out", required=True, help="Output path for synthetic APK")
    args = parser.parse_args()
    digest = create_synthetic_apk(Path(args.out))
    print(digest)
    return 0


if __name__ == "__main__":
    sys.exit(main())
