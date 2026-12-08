#!/usr/bin/env python3
"""Milestone 1: read-only HID++ 2.0 probe for a G305 behind a Lightspeed receiver.

Finds the receiver's HID++ interface, pings the mouse, lists its features, and reads
DPI, report rate, battery level and onboard/host mode. Nothing is written to the
mouse except read requests.

Usage:
    .venv/bin/python tools/probe.py [--device N] [--verbose]
"""
import argparse
import sys

from hidpp import FEATURE_NAMES, HidppError, Hidpp, open_receiver

# --- feature readers ---------------------------------------------------------


def list_features(h, device):
    count = h.call(device, 0x0001, 0)[0]
    features = []
    for i in range(1, count + 1):
        r = h.call(device, 0x0001, 1, bytes([i]))
        fid = int.from_bytes(r[0:2], "big")
        ftype, version = r[2], r[3]
        features.append((i, fid, ftype, version))
        h.feature_index.setdefault(fid, i)
    return features


def read_name(h, device):
    length = h.call(device, 0x0005, 0)[0]
    name = b""
    while len(name) < length:
        name += h.call(device, 0x0005, 1, bytes([len(name)]))[: length - len(name)]
    return name.decode("utf-8", "replace")


def decode_dpi_list(raw):
    """0x2201 getSensorDpiList: big-endian u16 values ending with 0. A value with the top
    three bits set (0xE000) is a step size meaning 'every N DPI between the neighbours'."""
    values = []
    for i in range(0, len(raw) - 1, 2):
        v = int.from_bytes(raw[i : i + 2], "big")
        if v == 0:
            break
        values.append(v)
    parts = []
    i = 0
    while i < len(values):
        v = values[i]
        if v >> 13 == 0b111 and parts and i + 1 < len(values):
            step = v & 0x1FFF
            parts[-1] = f"{parts[-1]}–{values[i + 1]} step {step}"
            i += 2
            continue
        parts.append(str(v))
        i += 1
    return ", ".join(parts)


def read_dpi(h, device):
    sensors = h.call(device, 0x2201, 0)[0]
    out = []
    for s in range(sensors):
        r = h.call(device, 0x2201, 2, bytes([s]))
        current = int.from_bytes(r[1:3], "big")
        default = int.from_bytes(r[3:5], "big")
        dpi_list = decode_dpi_list(h.call(device, 0x2201, 1, bytes([s]))[1:])
        out.append((s, current, default, dpi_list))
    return out


def read_report_rate(h, device):
    mask = h.call(device, 0x8060, 0)[0]
    supported = [n + 1 for n in range(8) if mask & (1 << n)]
    current_ms = h.call(device, 0x8060, 1)[0]
    return current_ms, supported


BATTERY_STATUS = {
    0: "discharging",
    1: "recharging",
    2: "almost full",
    3: "full",
    4: "slow recharge",
    5: "invalid battery",
    6: "thermal error",
}


def read_battery(h, device):
    """Battery status (0x1000) if present, else battery voltage (0x1001). Returns a string."""
    if h.get_feature(device, 0x1000) is not None:
        r = h.call(device, 0x1000, 0)
        level, next_level, status = r[0], r[1], r[2]
        return (
            f"{level}% via 0x1000 (next reported step {next_level}%, "
            f"status: {BATTERY_STATUS.get(status, f'unknown ({status})')})"
        )
    r = h.call(device, 0x1001, 0)
    millivolts = int.from_bytes(r[0:2], "big")
    flags = r[2]
    return f"{millivolts} mV via 0x1001 (flags 0x{flags:02X}, charging: {'yes' if flags & 0x80 else 'no'})"


def read_onboard_mode(h, device):
    mode = h.call(device, 0x8100, 2)[0]
    return {1: "onboard", 2: "host"}.get(mode, f"unknown ({mode})")


# --- main ----------------------------------------------------------------------


def section(title):
    print(f"\n== {title} ==")


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--device", type=lambda s: int(s, 0), default=1, help="device index behind the receiver (default 1)")
    ap.add_argument("--verbose", "-v", action="store_true", help="print raw HID++ traffic")
    args = ap.parse_args()

    dev, info = open_receiver()
    print(f"Receiver: {info['product_string']} (PID 0x{info['product_id']:04X}), interface {info['interface_number']}")

    h = Hidpp(dev, args.verbose)
    d = args.device
    try:
        try:
            major, minor = h.ping(d)
        except HidppError as e:
            sys.exit(f"Device 0x{d:02X} did not answer: {e}\nMove the mouse to wake it and run again.")
        print(f"Device 0x{d:02X}: HID++ {major}.{minor}")
        if major < 2:
            sys.exit("This device speaks HID++ 1.0 only; it is not a G305.")

        try:
            print(f"Name: {read_name(h, d)}")
        except HidppError as e:
            print(f"Name: unavailable ({e})")

        section("Features")
        for idx, fid, ftype, version in list_features(h, d):
            flags = []
            if ftype & 0x80:
                flags.append("obsolete")
            if ftype & 0x40:
                flags.append("hidden")
            if ftype & 0x20:
                flags.append("engineering")
            extra = f" [{', '.join(flags)}]" if flags else ""
            print(f"  {idx:2d}  0x{fid:04X}  v{version}  {FEATURE_NAMES.get(fid, '?')}{extra}")

        section("DPI (0x2201)")
        try:
            for s, current, default, dpi_list in read_dpi(h, d):
                print(f"  sensor {s}: current {current} DPI, default {default} DPI")
                print(f"  supported: {dpi_list}")
        except HidppError as e:
            print(f"  unavailable: {e}")

        section("Report rate (0x8060)")
        try:
            current_ms, supported = read_report_rate(h, d)
            rates = ", ".join(f"{1000 // ms} Hz" for ms in supported)
            print(f"  current: {current_ms} ms ({1000 // current_ms} Hz)" if current_ms else "  current: unknown")
            print(f"  supported: {rates}")
        except HidppError as e:
            print(f"  unavailable: {e}")

        section("Battery")
        try:
            print(f"  {read_battery(h, d)}")
        except HidppError as e:
            print(f"  unavailable: {e}")

        section("Onboard profiles (0x8100)")
        try:
            print(f"  mode: {read_onboard_mode(h, d)}")
        except HidppError as e:
            print(f"  unavailable: {e}")
    finally:
        dev.close()


if __name__ == "__main__":
    main()
