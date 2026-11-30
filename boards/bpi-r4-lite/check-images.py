#!/usr/bin/env python3
"""Check the BPI-R4 Lite whole-medium images against the pieces they are built from.

usage: check-images.py <dir with openwrt-mediatek-filogic-bananapi_bpi-r4-lite-* files>

emmc-img.bin   GPT with the partitions U-Boot expects; BL2 at 17k = emmc-preloader.bin
               (the installer copies these 512 sectors to mmcblk0boot0); FIP at 6656k =
               emmc-bl31-uboot.fip; production at 64M = squashfs-sysupgrade.itb
snand-img.bin  first bytes = snand-preloader.bin, UBI from 2 MiB with the volumes the
               Lite snand U-Boot environment uses: ubootenv, ubootenv2, fip (=
               snand-bl31-uboot.fip) and fit (= squashfs-sysupgrade.itb); the whole image
               fits the 256 MiB SPI-NAND (UBI partition 0x200000-0x10000000)

Exits non-zero on the first mismatch. Standard library only.
"""
import struct
import sys
import uuid

P = "openwrt-mediatek-filogic-bananapi_bpi-r4-lite-"
KIB, MIB = 1024, 1024 * 1024
failed = False


def ok(cond, msg):
    global failed
    print(("ok    " if cond else "FAIL  ") + msg)
    if not cond:
        failed = True


def read(d, name):
    with open(f"{d}/{P}{name}", "rb") as f:
        return f.read()


def gpt_partitions(img):
    hdr = img[512:1024]
    if hdr[:8] != b"EFI PART":
        return None
    entries_lba, count, size = struct.unpack_from("<QII", hdr, 72)
    parts = {}
    for i in range(count):
        e = img[entries_lba * 512 + i * size: entries_lba * 512 + (i + 1) * size]
        if e[:16] == b"\0" * 16:
            continue
        first, last = struct.unpack_from("<QQ", e, 32)
        name = e[56:128].decode("utf-16-le").rstrip("\0")
        parts[name] = (first * 512, (last - first + 1) * 512, str(uuid.UUID(bytes_le=e[:16])))
    return parts


def check_emmc(d):
    img = read(d, "emmc-img.bin")
    bl2, fip, itb = read(d, "emmc-preloader.bin"), read(d, "emmc-bl31-uboot.fip"), read(d, "squashfs-sysupgrade.itb")
    print(f"emmc-img.bin: {len(img)} bytes")
    parts = gpt_partitions(img)
    ok(parts is not None, "GPT header present")
    if parts:
        for name, (off, size, _) in sorted(parts.items(), key=lambda p: p[1][0]):
            print(f"      {name:12} {off // KIB:>8} KiB  {size // KIB:>8} KiB")
        for name, off in (("ubootenv", 4 * MIB), ("factory", 4608 * KIB), ("fip", 6656 * KIB),
                          ("recovery", 12 * MIB), ("production", 64 * MIB)):
            ok(name in parts and parts[name][0] == off, f"partition {name} at {off // KIB} KiB")
        if "production" in parts:
            ok(parts["production"][1] >= len(itb), "production partition holds the sysupgrade.itb")
    ok(len(bl2) <= 512 * 512, f"BL2 ({len(bl2)} bytes) fits the 512 sectors the installer copies to boot0")
    ok(img[17 * KIB:17 * KIB + len(bl2)] == bl2, "BL2 at 17 KiB = emmc-preloader.bin")
    ok(img[6656 * KIB:6656 * KIB + len(fip)] == fip, "FIP at 6656 KiB = emmc-bl31-uboot.fip")
    # append-image (include/image-commands.mk) strips the fwtool metadata trailer that only
    # sysupgrade reads, so the partition holds the itb without its last few hundred bytes.
    prod = img[64 * MIB:]
    trailer = itb[len(prod):]
    ok(prod == itb[:len(prod)] and 0 < len(trailer) < 4096 and b'"metadata_version"' in trailer,
       f"production at 64 MiB = squashfs-sysupgrade.itb without its fwtool metadata ({len(trailer)} B)")


def ubi_volumes(ubi, peb):
    """Volume name -> bytes, from a ubinize image (PEB size known, headers read from the image)."""
    names, lebs = {}, {}
    for off in range(0, len(ubi) - peb + 1, peb):
        ec = ubi[off:off + 64]
        if ec[:4] != b"UBI#":
            continue
        vid_off, data_off = struct.unpack_from(">II", ec, 16)
        vid = ubi[off + vid_off:off + vid_off + 64]
        if vid[:4] != b"UBI!":
            continue
        vol_id, lnum = struct.unpack_from(">II", vid, 8)
        data = ubi[off + data_off:off + peb]
        if vol_id == 0x7FFFEFFF:  # layout volume: the volume table
            for i in range(128):
                rec = data[i * 172:(i + 1) * 172]
                if len(rec) < 172:
                    break
                name_len = struct.unpack_from(">H", rec, 14)[0]
                if name_len:
                    names[i] = rec[16:16 + name_len].decode()
            continue
        lebs.setdefault(vol_id, {})[lnum] = data
    vols = {}
    for vol_id, blocks in lebs.items():
        vols[names.get(vol_id, f"id{vol_id}")] = b"".join(blocks[n] for n in sorted(blocks))
    for vol_id, name in names.items():  # empty volumes (no LEB written yet)
        vols.setdefault(name, b"")
    return vols


def check_snand(d):
    img = read(d, "snand-img.bin")
    bl2, fip, itb = read(d, "snand-preloader.bin"), read(d, "snand-bl31-uboot.fip"), read(d, "squashfs-sysupgrade.itb")
    print(f"snand-img.bin: {len(img)} bytes")
    ok(img[:len(bl2)] == bl2, "first bytes = snand-preloader.bin")
    ok(len(bl2) <= 2 * MIB, "BL2 fits the 2 MiB bl2-nand partition")
    ok(len(img) <= 256 * MIB, f"image fits the 256 MiB SPI-NAND ({len(img) / MIB:.1f} MiB)")
    ubi = img[2 * MIB:]
    ok(ubi[:4] == b"UBI#", "UBI starts at 2 MiB")
    vols = ubi_volumes(ubi, 128 * KIB)
    print("      volumes: " + ", ".join(f"{n} ({len(v)} B)" for n, v in sorted(vols.items())))
    for name in ("ubootenv", "ubootenv2", "fip", "fit"):
        ok(name in vols, f"UBI volume {name}")
    ok(vols.get("fip", b"")[:len(fip)] == fip, "volume fip = snand-bl31-uboot.fip")
    ok(vols.get("fit", b"")[:len(itb)] == itb, "volume fit = squashfs-sysupgrade.itb")


if __name__ == "__main__":
    if len(sys.argv) != 2:
        sys.exit(__doc__)
    check_emmc(sys.argv[1])
    check_snand(sys.argv[1])
    sys.exit(1 if failed else 0)
