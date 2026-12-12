#!/usr/bin/env python3
"""Write (and verify) a standard GPT on a raw disk image — stdlib only.

Why this exists: the GitHub ubuntu-24.04 runner's apt mirror does not carry
``gptfdisk``, and neither the local build host nor the builder images have
``sgdisk``. A GPT is only ~34 sectors of well-specified data, so generating it
here removes the last non-portable build dependency and makes the assembly
step testable everywhere (including ``selftest`` on any runner).

Layout (512-byte sectors), matching the Rockchip boot ROM expectations:

    LBA 0        protective MBR
    LBA 1        primary GPT header
    LBA 2..33    partition entry array (128 entries x 128 bytes)
    LBA 34..     unpartitioned space: idbloader @64, U-Boot @16384
    LBA 32768..  p1 boot, then p2 rootfs, then p3 vendor (back to back)
    last 33      backup entry array + backup GPT header

Usage:
    mkgpt.py write <image> <boot-bytes> <root-bytes> <vendor-bytes> [p1-start-lba]
        prints ``P1_START=<lba>`` / ``P2_START=<lba>`` / ``P3_START=<lba>``
        for the caller to source
    mkgpt.py verify <image>
    mkgpt.py selftest
"""

import argparse
import os
import struct
import sys
import tempfile
import uuid
import zlib

SECTOR = 512
N_ENTRIES = 128
ENTRY_SIZE = 128
ENTRY_ARRAY_BYTES = N_ENTRIES * ENTRY_SIZE          # 16384 = 32 sectors
ENTRY_SECTORS = ENTRY_ARRAY_BYTES // SECTOR
FIRST_USABLE = 2 + ENTRY_SECTORS                    # 34
HEADER_SIZE = 92

LINUX_FS_TYPE = uuid.UUID("0FC63DAF-8483-4772-8E79-3D69D8477DE4")
# Fixed GUIDs keep the image byte-for-byte reproducible across runs.
GUID_NS = uuid.NAMESPACE_URL
GUID_BASE = "https://cd1000-alpine.invalid/gpt"


def fixed_guid(name):
    return uuid.uuid5(GUID_NS, GUID_BASE + "/" + name)


def partition_entry(type_guid, part_guid, first_lba, last_lba, name):
    b = bytearray(ENTRY_SIZE)
    b[0:16] = type_guid.bytes_le          # GPT stores GUIDs in mixed endian
    b[16:32] = part_guid.bytes_le
    struct.pack_into("<Q", b, 32, first_lba)
    struct.pack_into("<Q", b, 40, last_lba)
    struct.pack_into("<Q", b, 48, 0)      # attributes
    label = name.encode("utf-16-le")[:72]
    b[56:56 + len(label)] = label
    return bytes(b)


def gpt_header(current_lba, backup_lba, last_usable, disk_guid,
              entries_lba, entries_crc):
    b = bytearray(HEADER_SIZE)
    b[0:8] = b"EFI PART"
    struct.pack_into("<I", b, 8, 0x00010000)   # revision 1.0
    struct.pack_into("<I", b, 12, HEADER_SIZE)
    struct.pack_into("<I", b, 16, 0)           # header CRC placeholder
    struct.pack_into("<I", b, 20, 0)           # reserved
    struct.pack_into("<Q", b, 24, current_lba)
    struct.pack_into("<Q", b, 32, backup_lba)
    struct.pack_into("<Q", b, 40, FIRST_USABLE)
    struct.pack_into("<Q", b, 48, last_usable)
    b[56:72] = disk_guid.bytes_le
    struct.pack_into("<Q", b, 72, entries_lba)
    struct.pack_into("<I", b, 80, N_ENTRIES)
    struct.pack_into("<I", b, 84, ENTRY_SIZE)
    struct.pack_into("<I", b, 88, entries_crc)
    crc = zlib.crc32(bytes(b)) & 0xFFFFFFFF
    struct.pack_into("<I", b, 16, crc)
    return bytes(b)


def protective_mbr(total_sectors):
    mbr = bytearray(SECTOR)
    # One 0xEE partition covering the whole disk, starting at LBA 1.
    off = 446
    mbr[off] = 0x00                                   # not bootable
    mbr[off + 1:off + 4] = b"\x00\x02\x00"           # start CHS
    mbr[off + 4] = 0xEE                              # GPT protective
    mbr[off + 5:off + 8] = b"\xff\xff\xff"           # end CHS
    struct.pack_into("<I", mbr, off + 8, 1)
    struct.pack_into("<I", mbr, off + 12,
                     min(total_sectors - 1, 0xFFFFFFFF))
    mbr[510] = 0x55
    mbr[511] = 0xAA
    return bytes(mbr)


def read_sectors(f, lba, count=1):
    f.seek(lba * SECTOR)
    return f.read(count * SECTOR)


def write_gpt(path, boot_bytes, root_bytes, vendor_bytes, p1_start):
    if boot_bytes <= 0 or root_bytes <= 0 or vendor_bytes <= 0:
        raise ValueError("partition sizes must be positive")
    if boot_bytes % SECTOR or root_bytes % SECTOR or vendor_bytes % SECTOR:
        raise ValueError("partition sizes must be 512-byte aligned")

    size = os.path.getsize(path)
    if size % SECTOR:
        raise ValueError("disk image size is not a multiple of 512")
    total_sectors = size // SECTOR
    if total_sectors < FIRST_USABLE + 64:
        raise ValueError("disk image too small for a GPT")

    boot_sectors = boot_bytes // SECTOR
    root_sectors = root_bytes // SECTOR
    vendor_sectors = vendor_bytes // SECTOR
    p1_last = p1_start + boot_sectors - 1
    p2_first = p1_last + 1
    p2_last = p2_first + root_sectors - 1
    p3_first = p2_last + 1
    p3_last = p3_first + vendor_sectors - 1

    backup_header_lba = total_sectors - 1
    backup_entries_lba = backup_header_lba - ENTRY_SECTORS   # total-33
    last_usable = backup_entries_lba - 1                     # total-34
    if p1_start < FIRST_USABLE:
        raise ValueError("p1 starts before the first usable LBA")
    if p3_last > last_usable:
        raise ValueError(
            "partitions overrun the GPT usable area "
            "(p3_last=%d > last_usable=%d)" % (p3_last, last_usable))

    disk_guid = fixed_guid("disk")
    entries = bytearray(ENTRY_ARRAY_BYTES)
    entries[0:ENTRY_SIZE] = partition_entry(
        LINUX_FS_TYPE, fixed_guid("p1-boot"), p1_start, p1_last, "boot")
    entries[ENTRY_SIZE:2 * ENTRY_SIZE] = partition_entry(
        LINUX_FS_TYPE, fixed_guid("p2-rootfs"), p2_first, p2_last, "rootfs")
    entries[2 * ENTRY_SIZE:3 * ENTRY_SIZE] = partition_entry(
        LINUX_FS_TYPE, fixed_guid("p3-vendor"), p3_first, p3_last, "vendor")
    entries_crc = zlib.crc32(bytes(entries)) & 0xFFFFFFFF

    primary = gpt_header(1, backup_header_lba, last_usable,
                         disk_guid, 2, entries_crc)
    backup = gpt_header(backup_header_lba, 1, last_usable,
                        disk_guid, backup_entries_lba, entries_crc)

    zero = b"\x00" * (34 * SECTOR)
    with open(path, "r+b") as f:
        # Wipe both metadata areas so re-runs are deterministic.
        f.seek(0)
        f.write(zero)
        f.seek((total_sectors - 34) * SECTOR)
        f.write(zero)

        f.seek(0)
        f.write(protective_mbr(total_sectors))
        f.seek(2 * SECTOR)
        f.write(entries)
        f.seek(1 * SECTOR)
        f.write(primary.ljust(SECTOR, b"\x00"))
        f.seek(backup_entries_lba * SECTOR)
        f.write(entries)
        f.seek(backup_header_lba * SECTOR)
        f.write(backup.ljust(SECTOR, b"\x00"))
        f.flush()

    return p1_start, p2_first, p3_first


def _parse_header(buf):
    if len(buf) < HEADER_SIZE or buf[0:8] != b"EFI PART":
        raise ValueError("bad GPT header signature")
    (sig, rev, hsize, crc, _res, current, backup, first, last,
     guid, entries_lba, n_entries, entry_size,
     entries_crc) = struct.unpack_from("<8sIIIIQQQQ16sQIII", buf, 0)
    if hsize != HEADER_SIZE or n_entries != N_ENTRIES or entry_size != ENTRY_SIZE:
        raise ValueError("unexpected GPT header geometry")
    check = bytearray(buf[:HEADER_SIZE])
    struct.pack_into("<I", check, 16, 0)
    if (zlib.crc32(bytes(check)) & 0xFFFFFFFF) != crc:
        raise ValueError("GPT header CRC mismatch")
    return {
        "current": current, "backup": backup, "first": first, "last": last,
        "entries_lba": entries_lba, "entries_crc": entries_crc,
    }


def verify(path):
    size = os.path.getsize(path)
    total = size // SECTOR
    with open(path, "rb") as f:
        mbr = read_sectors(f, 0)
        if mbr[510:512] != b"\x55\xaa" or mbr[446 + 4] != 0xEE:
            raise ValueError("protective MBR missing or invalid")

        primary = _parse_header(read_sectors(f, 1))
        if primary["current"] != 1 or primary["backup"] != total - 1:
            raise ValueError("primary header LBA pointers wrong")
        if primary["first"] != FIRST_USABLE or primary["last"] != total - 34:
            raise ValueError("usable LBA range wrong")

        ent = read_sectors(f, primary["entries_lba"], ENTRY_SECTORS)
        if (zlib.crc32(ent) & 0xFFFFFFFF) != primary["entries_crc"]:
            raise ValueError("partition entry array CRC mismatch")

        backup = _parse_header(read_sectors(f, total - 1))
        if backup["current"] != total - 1 or backup["backup"] != 1:
            raise ValueError("backup header LBA pointers wrong")
        if backup["entries_crc"] != primary["entries_crc"]:
            raise ValueError("backup/primary entry CRC differ")
        bent = read_sectors(f, backup["entries_lba"], ENTRY_SECTORS)
        if bent != ent:
            raise ValueError("backup entry array differs")

        def part(i):
            e = ent[i * ENTRY_SIZE:(i + 1) * ENTRY_SIZE]
            first, last = struct.unpack_from("<QQ", e, 32)
            guid = uuid.UUID(bytes_le=e[16:32])
            if uuid.UUID(bytes_le=e[0:16]) == LINUX_FS_TYPE and first:
                return first, last, guid
            return None

        p1, p2, p3 = part(0), part(1), part(2)
        if not p1 or not p2 or not p3:
            raise ValueError("expected three Linux filesystem partitions")
        if p2[0] != p1[1] + 1:
            raise ValueError("p2 must follow p1 back to back")
        if p3[0] != p2[1] + 1:
            raise ValueError("p3 must follow p2 back to back")
        if p3[1] > primary["last"]:
            raise ValueError("partition exceeds usable LBA range")
    return p1[0], p2[0], p3[0]


def selftest():
    # 64 MiB disk, 4 MiB boot, 8 MiB rootfs, 8 MiB vendor — enough to
    # exercise every path.
    fd, tmp = tempfile.mkstemp(prefix="mkgpt-selftest-", suffix=".img")
    os.close(fd)
    try:
        with open(tmp, "wb") as f:
            f.truncate(64 * 1024 * 1024)
        p1, p2, p3 = write_gpt(
            tmp, 4 * 1024 * 1024, 8 * 1024 * 1024, 8 * 1024 * 1024, 32768)
        v1, v2, v3 = verify(tmp)
        if (p1, p2, p3) != (v1, v2, v3):
            raise ValueError("selftest offset mismatch")
        # Corruption must be detected.
        with open(tmp, "r+b") as f:
            f.seek(2 * SECTOR + 40)
            f.write(b"\x00")
        try:
            verify(tmp)
        except ValueError:
            pass
        else:
            raise ValueError("CRC check failed to detect a corrupted entry")
        print("mkgpt selftest OK: p1=%d p2=%d p3=%d "
              "(GPT + CRC + backup verified)" % (p1, p2, p3))
    finally:
        os.unlink(tmp)


def main():
    ap = argparse.ArgumentParser(description=__doc__)
    sub = ap.add_subparsers(dest="cmd")
    w = sub.add_parser("write")
    w.add_argument("image")
    w.add_argument("boot_bytes", type=int)
    w.add_argument("root_bytes", type=int)
    w.add_argument("vendor_bytes", type=int)
    w.add_argument("p1_start", nargs="?", type=int, default=32768)
    v = sub.add_parser("verify")
    v.add_argument("image")
    sub.add_parser("selftest")
    args = ap.parse_args()

    try:
        if args.cmd == "write":
            p1, p2, p3 = write_gpt(args.image, args.boot_bytes,
                                   args.root_bytes, args.vendor_bytes,
                                   args.p1_start)
            print("P1_START=%d" % p1)
            print("P2_START=%d" % p2)
            print("P3_START=%d" % p3)
        elif args.cmd == "verify":
            p1, p2, p3 = verify(args.image)
            print("GPT OK: p1=%d p2=%d p3=%d" % (p1, p2, p3))
        elif args.cmd == "selftest":
            selftest()
        else:
            ap.print_help()
            return 2
    except (OSError, ValueError) as exc:
        print("mkgpt: ERROR: %s" % exc, file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
