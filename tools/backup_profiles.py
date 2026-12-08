#!/usr/bin/env python3
"""Milestone 2: back up the G305's onboard profile memory (read-only).

Reads every user sector (0x0000..) and ROM sector (0x0100..) that the mouse will give
us through Onboard Profiles (0x8100) memoryRead, reads each one twice to make sure the
data is stable, checks the CRC, and writes everything to a JSON file in backups/.

Nothing is written to the mouse.

Usage:
    .venv/bin/python tools/backup_profiles.py [--device N] [--out FILE]
"""

import argparse
import datetime
import json
import pathlib
import sys

from hidpp import HidppError, Hidpp, open_receiver

ONBOARD_PROFILES = 0x8100
FN_GET_DESCRIPTION = 0
FN_GET_MODE = 2
FN_GET_CURRENT_PROFILE = 4
FN_MEMORY_READ = 5

USER_BASE = 0x0000
ROM_BASE = 0x0100

REPO_ROOT = pathlib.Path(__file__).resolve().parent.parent


def crc_ccitt(data, crc=0xFFFF):
    """CRC-16/CCITT-FALSE, the checksum stored big-endian in a sector's last two bytes."""
    for byte in data:
        crc ^= byte << 8
        for _ in range(8):
            crc = ((crc << 1) ^ 0x1021) if crc & 0x8000 else (crc << 1)
            crc &= 0xFFFF
    return crc


def read_description(h, d):
    r = h.call(d, ONBOARD_PROFILES, FN_GET_DESCRIPTION)
    return {
        "memory_model": r[0],
        "profile_format": r[1],
        "macro_format": r[2],
        "profile_count": r[3],
        "profile_count_oob": r[4],
        "button_count": r[5],
        "sector_count": r[6],
        "sector_size": int.from_bytes(r[7:9], "big"),
        "mechanical_layout": r[9],
        "various_info": r[10],
        "raw": r.hex(),
    }


def read_sector(h, d, sector, size):
    """Read a whole sector 16 bytes at a time. The last read is shifted back so it ends
    exactly at the sector boundary, as libratbag does, since reads past the end fail."""
    data = bytearray(size)
    offset = 0
    while offset < size:
        start = min(offset, size - 16)
        chunk = h.call(d, ONBOARD_PROFILES, FN_MEMORY_READ, sector.to_bytes(2, "big") + start.to_bytes(2, "big"))
        data[start : start + 16] = chunk[:16]
        offset = start + 16
    return bytes(data)


def describe_crc(data):
    stored = int.from_bytes(data[-2:], "big")
    computed = crc_ccitt(data[:-2])
    return stored, computed


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--device", type=lambda s: int(s, 0), default=1, help="device index behind the receiver (default 1)")
    ap.add_argument("--out", type=pathlib.Path, help="output file (default backups/g305-<timestamp>.json)")
    args = ap.parse_args()

    dev, info = open_receiver()
    h = Hidpp(dev)
    d = args.device
    try:
        try:
            h.ping(d)
        except HidppError as e:
            sys.exit(f"Device 0x{d:02X} did not answer: {e}\nMove the mouse to wake it and run again.")

        if h.get_feature(d, ONBOARD_PROFILES) is None:
            sys.exit("This device has no Onboard Profiles feature (0x8100).")

        desc = read_description(h, d)
        size = desc["sector_size"]
        mode = h.call(d, ONBOARD_PROFILES, FN_GET_MODE)[0]
        current = int.from_bytes(h.call(d, ONBOARD_PROFILES, FN_GET_CURRENT_PROFILE)[0:2], "big")
        print(
            f"Memory: {desc['sector_count']} sectors x {size} bytes, {desc['profile_count']} profile(s), "
            f"{desc['button_count']} buttons; mode {'onboard' if mode == 1 else 'host' if mode == 2 else mode}, "
            f"current profile sector 0x{current:04X}"
        )

        sectors = {}
        unreadable = []
        for base in (USER_BASE, ROM_BASE):
            for n in range(desc["sector_count"]):
                sector = base + n
                try:
                    first = read_sector(h, d, sector, size)
                except HidppError as e:
                    unreadable.append({"sector": f"0x{sector:04X}", "error": str(e)})
                    continue
                second = read_sector(h, d, sector, size)
                if first != second:
                    sys.exit(f"Sector 0x{sector:04X} read differently twice; not writing a backup.")
                stored, computed = describe_crc(first)
                # Only user sectors carry a CRC. ROM sectors (factory profile, firmware
                # tables) leave those bytes as data or 0xFFFF, so there is nothing to check.
                crc_ok = stored == computed if base == USER_BASE else None
                sectors[f"0x{sector:04X}"] = {
                    "kind": "rom" if base == ROM_BASE else "user",
                    "crc_stored": f"0x{stored:04X}",
                    "crc_computed": f"0x{computed:04X}",
                    "crc_ok": crc_ok,
                    "data": first.hex(),
                }
                if crc_ok is None:
                    crc_note = "ROM, no CRC"
                elif crc_ok:
                    crc_note = "CRC ok"
                else:
                    crc_note = f"CRC MISMATCH (stored 0x{stored:04X}, computed 0x{computed:04X})"
                print(f"  0x{sector:04X}  {'rom ' if base == ROM_BASE else 'user'}  read OK  {crc_note}")
        if unreadable:
            print(f"  {len(unreadable)} other sector(s) not readable (unused): {', '.join(u['sector'] for u in unreadable)}")
        if not sectors:
            sys.exit("No sectors could be read; nothing to back up.")

        now = datetime.datetime.now().astimezone()
        backup = {
            "format": "g305-onboard-backup/1",
            "created": now.isoformat(timespec="seconds"),
            "receiver_pid": f"0x{info['product_id']:04X}",
            "device_index": d,
            "onboard_mode": mode,
            "current_profile_sector": f"0x{current:04X}",
            "description": desc,
            "sectors": sectors,
            "unreadable": unreadable,
        }
        out = args.out or REPO_ROOT / "backups" / f"g305-{now.strftime('%Y%m%d-%H%M%S')}.json"
        out.parent.mkdir(parents=True, exist_ok=True)
        out.write_text(json.dumps(backup, indent=2) + "\n")
        print(f"\nSaved {len(sectors)} sector(s) to {out}")
    finally:
        dev.close()


if __name__ == "__main__":
    main()
