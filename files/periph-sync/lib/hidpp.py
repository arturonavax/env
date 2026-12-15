"""Pure HID++ 2.0 protocol codec for Logitech CHANGE_HOST (0x1814)."""

from __future__ import annotations

import time
from abc import ABC, abstractmethod
from typing import Optional

REPORT_SHORT = 0x10
REPORT_LONG = 0x11
SHORT_LEN = 7
LONG_LEN = 20

BLE_DEVICE_INDEX = 0xFF
BOLT_DEVICE_INDICES = (0x01, 0x02, 0x03, 0x04, 0x05, 0x06)

USAGE_PAGE_BLE = 0xFF43
USAGE_PAGE_BOLT = 0xFF00

FEATURE_ROOT = 0x0000
FEATURE_CHANGE_HOST = 0x1814

FUNC_GET_FEATURE = 0x00
FUNC_SET_CURRENT_HOST = 0x01

SW_ID = 0x0A
ERROR_FEATURE_HIDPP10 = 0x8F
ERROR_FEATURE_HIDPP20 = 0xFF


class HidppError(RuntimeError):
    """Raised when a device returns a HID++ error frame or invalid response."""


class HidTransport(ABC):
    """Abstract bidirectional HID transport."""

    @abstractmethod
    def write(self, data: bytes) -> None:
        """Write an output report frame."""

    @abstractmethod
    def read(self, timeout_ms: int = 500) -> Optional[bytes]:
        """Read an input report frame within timeout_ms, or None on timeout."""

    def drain(self, max_frames: int = 32) -> int:
        """Discard stale queued input reports before issuing a synchronous query."""
        drained = 0
        for _ in range(max_frames):
            if self.read(timeout_ms=0) is None:
                break
            drained += 1
        return drained


def build_get_feature_frame(
    device_index: int,
    feature_id: int = FEATURE_CHANGE_HOST,
    sw_id: int = SW_ID,
    long_report: bool = True,
) -> bytes:
    """Build a Root Feature (0x0000) getFeature(feature_id) HID++ 2.0 request."""
    report_id = REPORT_LONG if long_report else REPORT_SHORT
    total_len = LONG_LEN if long_report else SHORT_LEN
    fn_sw = ((FUNC_GET_FEATURE & 0x0F) << 4) | (sw_id & 0x0F)
    buf = bytearray(total_len)
    buf[0] = report_id
    buf[1] = device_index & 0xFF
    buf[2] = 0x00
    buf[3] = fn_sw
    buf[4] = (feature_id >> 8) & 0xFF
    buf[5] = feature_id & 0xFF
    return bytes(buf)


def parse_get_feature_response(
    frame: bytes,
    expected_device_index: int,
    sw_id: int = SW_ID,
) -> Optional[int]:
    """Parse Root Feature getFeature response and return dynamic feature_index."""
    if len(frame) < SHORT_LEN:
        return None
    if frame[0] not in (REPORT_SHORT, REPORT_LONG):
        return None
    if frame[1] != (expected_device_index & 0xFF):
        return None

    if frame[2] == ERROR_FEATURE_HIDPP20 and (frame[3] & 0x0F) == (sw_id & 0x0F):
        err_code = frame[5] if len(frame) > 5 else 0
        raise HidppError(f"HID++ 2.0 error 0x{err_code:02X} on feature lookup")
    if frame[2] == ERROR_FEATURE_HIDPP10:
        err_code = frame[5] if len(frame) > 5 else 0
        raise HidppError(f"HID++ 1.0 error 0x{err_code:02X} on device 0x{frame[1]:02X}")

    if frame[2] != 0x00:
        return None
    if (frame[3] >> 4) != FUNC_GET_FEATURE or (frame[3] & 0x0F) != (sw_id & 0x0F):
        return None

    feature_index = frame[4]
    if feature_index == 0:
        raise HidppError("Feature 0x1814 (CHANGE_HOST) not supported by device")
    return feature_index


def build_set_current_host_frame(
    device_index: int,
    feature_index: int,
    target_slot_1based: int,
    sw_id: int = SW_ID,
    long_report: bool = True,
) -> bytes:
    """Build CHANGE_HOST (0x1814) setCurrentHost frame with 0-based host index."""
    if not 1 <= target_slot_1based <= 3:
        raise ValueError(f"target_slot must be 1..3, got {target_slot_1based}")
    if feature_index <= 0:
        raise ValueError(f"feature_index must be > 0, got {feature_index}")

    report_id = REPORT_LONG if long_report else REPORT_SHORT
    total_len = LONG_LEN if long_report else SHORT_LEN
    fn_sw = ((FUNC_SET_CURRENT_HOST & 0x0F) << 4) | (sw_id & 0x0F)
    buf = bytearray(total_len)
    buf[0] = report_id
    buf[1] = device_index & 0xFF
    buf[2] = feature_index & 0xFF
    buf[3] = fn_sw
    buf[4] = (target_slot_1based - 1) & 0xFF
    return bytes(buf)


class HidppClient:
    """High-level HID++ 2.0 client for dynamic feature discovery and host switching."""

    def __init__(self, transport: HidTransport, sw_id: int = SW_ID) -> None:
        self.transport = transport
        self.sw_id = sw_id

    def discover_change_host_index(
        self,
        device_index: int,
        timeout_ms: int = 800,
        retries: int = 2,
    ) -> int:
        req = build_get_feature_frame(
            device_index=device_index,
            feature_id=FEATURE_CHANGE_HOST,
            sw_id=self.sw_id,
            long_report=True,
        )
        last_err: Optional[HidppError] = None
        for attempt in range(max(1, retries)):
            self.transport.drain()
            self.transport.write(req)

            deadline = time.monotonic() + (timeout_ms / 1000.0)
            while time.monotonic() < deadline:
                remaining_ms = max(20, int((deadline - time.monotonic()) * 1000))
                frame = self.transport.read(timeout_ms=remaining_ms)
                if frame is None:
                    continue
                idx = parse_get_feature_response(
                    frame=frame,
                    expected_device_index=device_index,
                    sw_id=self.sw_id,
                )
                if idx is not None:
                    return idx
            last_err = HidppError(
                f"Timeout waiting for getFeature(0x1814) response on device 0x{device_index:02X} (attempt {attempt + 1})"
            )

        assert last_err is not None
        raise last_err

    def switch_host_with_index(
        self,
        device_index: int,
        feature_index: int,
        target_slot_1based: int,
    ) -> None:
        """Emit setCurrentHost(target_slot - 1) using a known/cached feature_index."""
        req = build_set_current_host_frame(
            device_index=device_index,
            feature_index=feature_index,
            target_slot_1based=target_slot_1based,
            sw_id=self.sw_id,
            long_report=True,
        )
        self.transport.write(req)

    def switch_host(
        self,
        device_index: int,
        target_slot_1based: int,
        timeout_ms: int = 800,
    ) -> int:
        feature_index = self.discover_change_host_index(
            device_index=device_index,
            timeout_ms=timeout_ms,
        )
        self.switch_host_with_index(device_index, feature_index, target_slot_1based)
        return feature_index
