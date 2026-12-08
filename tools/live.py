#!/usr/bin/env python3
"""Milestone 3: change live settings (mode, DPI, report rate) on a G305.

These commands change the mouse's current state only. They never write its onboard
profile memory, so a power cycle or `mode onboard` brings back the stored profile.

Usage:
    .venv/bin/python tools/live.py status
    .venv/bin/python tools/live.py mode host|onboard
    .venv/bin/python tools/live.py dpi 800
    .venv/bin/python tools/live.py rate 500
Commands can be chained: `live.py mode host dpi 800 rate 500 status`.
"""

import argparse
import sys

from hidpp import HidppError, Hidpp, open_receiver

ONBOARD_PROFILES = 0x8100
ADJUSTABLE_DPI = 0x2201
REPORT_RATE = 0x8060

MODES = {"onboard": 1, "host": 2}
MODE_NAMES = {v: k for k, v in MODES.items()}


def get_mode(h, d):
    m = h.call(d, ONBOARD_PROFILES, 2)[0]
    return MODE_NAMES.get(m, f"unknown ({m})")


def set_mode(h, d, name):
    h.call(d, ONBOARD_PROFILES, 1, bytes([MODES[name]]))


def get_dpi(h, d, sensor=0):
    r = h.call(d, ADJUSTABLE_DPI, 2, bytes([sensor]))
    return int.from_bytes(r[1:3], "big")


def dpi_range(h, d, sensor=0):
    """Returns (min, max, step) for a sensor that reports its DPI as a stepped range,
    or a sorted list of allowed values for one that reports discrete values."""
    raw = h.call(d, ADJUSTABLE_DPI, 1, bytes([sensor]))[1:]
    values = []
    for i in range(0, len(raw) - 1, 2):
        v = int.from_bytes(raw[i : i + 2], "big")
        if v == 0:
            break
        values.append(v)
    if len(values) == 3 and values[1] >> 13 == 0b111:
        return values[0], values[2], values[1] & 0x1FFF
    return sorted(values)


def set_dpi(h, d, dpi, sensor=0):
    allowed = dpi_range(h, d, sensor)
    if isinstance(allowed, tuple):
        lo, hi, step = allowed
        if not (lo <= dpi <= hi and (dpi - lo) % step == 0):
            raise SystemExit(f"DPI {dpi} not supported: use {lo}–{hi} in steps of {step}")
    elif dpi not in allowed:
        raise SystemExit(f"DPI {dpi} not supported: use one of {allowed}")
    h.call(d, ADJUSTABLE_DPI, 3, bytes([sensor]) + dpi.to_bytes(2, "big"))


def get_rate(h, d):
    """Current report rate in Hz."""
    ms = h.call(d, REPORT_RATE, 1)[0]
    return 1000 // ms if ms else 0


def set_rate(h, d, hz):
    mask = h.call(d, REPORT_RATE, 0)[0]
    supported = {1000 // (n + 1): n + 1 for n in range(8) if mask & (1 << n)}
    if hz not in supported:
        raise SystemExit(f"{hz} Hz not supported: use one of {sorted(supported)}")
    h.call(d, REPORT_RATE, 2, bytes([supported[hz]]))


def status(h, d):
    print(f"mode {get_mode(h, d)}, DPI {get_dpi(h, d)}, report rate {get_rate(h, d)} Hz")


def parse_commands(words):
    cmds = []
    i = 0
    while i < len(words):
        w = words[i]
        if w == "status":
            cmds.append(("status", None))
            i += 1
        elif w in ("mode", "dpi", "rate") and i + 1 < len(words):
            arg = words[i + 1]
            if w == "mode" and arg not in MODES:
                raise SystemExit("mode must be 'host' or 'onboard'")
            cmds.append((w, arg if w == "mode" else int(arg)))
            i += 2
        else:
            raise SystemExit(f"don't understand {' '.join(words[i:])!r}; see --help")
    return cmds or [("status", None)]


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--device", type=lambda s: int(s, 0), default=1, help="device index behind the receiver (default 1)")
    ap.add_argument("--verbose", "-v", action="store_true", help="print raw HID++ traffic")
    ap.add_argument("commands", nargs="*", help="status | mode host|onboard | dpi N | rate HZ")
    args = ap.parse_args()
    cmds = parse_commands(args.commands)

    dev, _ = open_receiver()
    h = Hidpp(dev, args.verbose)
    d = args.device
    try:
        try:
            h.ping(d)
        except HidppError as e:
            sys.exit(f"Device 0x{d:02X} did not answer: {e}\nMove the mouse to wake it and run again.")
        for cmd, arg in cmds:
            try:
                if cmd == "status":
                    status(h, d)
                elif cmd == "mode":
                    set_mode(h, d, arg)
                    print(f"set mode {arg} -> now {get_mode(h, d)}")
                elif cmd == "dpi":
                    set_dpi(h, d, arg)
                    print(f"set DPI {arg} -> now {get_dpi(h, d)}")
                elif cmd == "rate":
                    set_rate(h, d, arg)
                    print(f"set rate {arg} Hz -> now {get_rate(h, d)} Hz")
            except HidppError as e:
                print(f"{cmd} {arg if arg is not None else ''}: failed: {e}")
    finally:
        dev.close()


if __name__ == "__main__":
    main()
