"""Minimal HID++ 2.0 transport for a Logitech device behind a Lightspeed receiver.

Shared by the tools in this folder. Uses hidapi (`pip install hidapi`).
"""

import sys
import time

import hid

LOGITECH_VID = 0x046D
HIDPP_USAGE_PAGE = 0xFF00

REPORT_SHORT = 0x10  # 7 bytes
REPORT_LONG = 0x11  # 20 bytes
LONG_LEN = 20

RECEIVER_INDEX = 0xFF
SW_ID = 0x0A  # any non-zero nibble; lets us tell our replies from notifications

HIDPP10_ERRORS = {
    0x01: "invalid sub-ID",
    0x02: "invalid address",
    0x03: "invalid value",
    0x04: "connection failed",
    0x05: "too many devices",
    0x06: "already exists",
    0x07: "busy",
    0x08: "unknown device (nothing paired in this slot)",
    0x09: "resource error (device asleep or out of range?)",
    0x0A: "request unavailable",
    0x0B: "invalid parameter value",
    0x0C: "wrong PIN code",
}

HIDPP20_ERRORS = {
    0x01: "unknown",
    0x02: "invalid argument",
    0x03: "out of range",
    0x04: "hardware error",
    0x05: "Logitech internal",
    0x06: "invalid feature index",
    0x07: "invalid function",
    0x08: "busy",
    0x09: "unsupported",
}

FEATURE_NAMES = {
    0x0000: "Root",
    0x0001: "Feature set",
    0x0002: "Feature info",
    0x0003: "Device FW version",
    0x0005: "Device name",
    0x0007: "Device friendly name",
    0x0020: "Config change",
    0x00C2: "DFU control (signed)",
    0x00D0: "DFU",
    0x1000: "Battery status",
    0x1001: "Battery voltage",
    0x1004: "Unified battery",
    0x1300: "LED control",
    0x1800: "Generic test",
    0x1802: "Device reset",
    0x1803: "GPIO access",
    0x1805: "OOB state",
    0x1806: "Configurable device properties",
    0x1830: "Power modes",
    0x1D4B: "Wireless device status",
    0x1890: "RF test",
    0x1E00: "Enable hidden features",
    0x1EB0: "TDE access",
    0x2200: "Mouse pointer",
    0x2201: "Adjustable DPI",
    0x2205: "Pointer motion scaling",
    0x8060: "Report rate",
    0x8061: "Extended report rate",
    0x8070: "Color LED effects",
    0x8090: "Mode status",
    0x8100: "Onboard profiles",
    0x8110: "Mouse button spy",
}


class HidppError(Exception):
    pass


class Hidpp:
    def __init__(self, dev, verbose=False):
        self.dev = dev
        self.verbose = verbose
        self.feature_index = {}  # feature id -> index, filled lazily

    # --- transport -----------------------------------------------------------

    def _write(self, msg):
        if self.verbose:
            print("  >>", msg.hex(" "))
        self.dev.write(list(msg))

    def _read(self, timeout_ms):
        data = self.dev.read(64, timeout_ms)
        if data and self.verbose:
            print("  <<", bytes(data).hex(" "))
        return bytes(data) if data else b""

    def request(self, device, feature_idx, function, params=b"", timeout=2.0):
        """Send a long HID++ 2.0 request and return the 16 parameter bytes of the reply."""
        msg = bytes([REPORT_LONG, device, feature_idx, (function << 4) | SW_ID]) + bytes(params)
        msg = msg.ljust(LONG_LEN, b"\x00")
        self._write(msg)

        deadline = time.monotonic() + timeout
        while True:
            remaining = int((deadline - time.monotonic()) * 1000)
            if remaining <= 0:
                raise HidppError(
                    f"timeout waiting for reply (device 0x{device:02X}, feature index {feature_idx}, fn {function})"
                )
            r = self._read(remaining)
            if len(r) < 7 or r[0] not in (REPORT_SHORT, REPORT_LONG) or r[1] != device:
                continue
            # HID++ 1.0 error from the receiver: 0x8F, then the sub-ID/address we sent.
            if r[2] == 0x8F and r[3] == feature_idx and r[4] == msg[3]:
                code = r[5]
                raise HidppError(f"HID++ 1.0 error 0x{code:02X}: {HIDPP10_ERRORS.get(code, 'unknown')}")
            # HID++ 2.0 error: 0xFF, then the feature index and function/swid we sent.
            if r[2] == 0xFF and r[3] == feature_idx and r[4] == msg[3]:
                code = r[5]
                raise HidppError(f"HID++ 2.0 error 0x{code:02X}: {HIDPP20_ERRORS.get(code, 'unknown')}")
            if r[2] == feature_idx and r[3] == msg[3]:
                return r[4:]
            # Anything else is a notification or an unrelated reply; keep waiting.

    # --- root feature --------------------------------------------------------

    def ping(self, device):
        """Root.getProtocolVersion. Returns (major, minor)."""
        marker = 0x5A
        r = self.request(device, 0x00, 1, bytes([0, 0, marker]))
        if r[2] != marker:
            raise HidppError("ping reply had the wrong marker byte")
        return r[0], r[1]

    def get_feature(self, device, feature_id):
        """Root.getFeature. Returns the feature's index, or None if the device lacks it."""
        if feature_id in self.feature_index:
            return self.feature_index[feature_id]
        r = self.request(device, 0x00, 0, feature_id.to_bytes(2, "big"))
        idx = r[0] if r[0] != 0 else None
        self.feature_index[feature_id] = idx
        return idx

    def call(self, device, feature_id, function, params=b""):
        idx = self.get_feature(device, feature_id)
        if idx is None:
            raise HidppError(f"device does not support feature 0x{feature_id:04X}")
        return self.request(device, idx, function, params)


def open_receiver():
    candidates = [
        d for d in hid.enumerate(LOGITECH_VID, 0) if d["usage_page"] == HIDPP_USAGE_PAGE and d["usage"] in (1, 2)
    ]
    if not candidates:
        sys.exit("No Logitech HID++ interface found. Is the Lightspeed receiver plugged in?")
    # Prefer the long-report collection; on macOS both share one IOHIDDevice anyway.
    candidates.sort(key=lambda d: d["usage"] != 2)
    info = candidates[0]
    dev = hid.device()
    try:
        dev.open_path(info["path"])
    except OSError as e:
        sys.exit(
            f"Could not open the receiver's HID++ interface: {e}\n"
            "If this is a permission error, grant Input Monitoring to your terminal in\n"
            "System Settings > Privacy & Security > Input Monitoring, then restart the terminal."
        )
    return dev, info
