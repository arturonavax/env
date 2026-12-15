"""Extensible target device drivers (HID++ 2.0, custom command, signaler)."""

from __future__ import annotations

import logging
import os
import platform
import select
import shlex
import subprocess
from abc import ABC, abstractmethod
from dataclasses import dataclass
from pathlib import Path
from typing import Callable, Dict, List, Optional, Tuple

from .config import TargetDeviceConfig
from .hidpp import (
    BLE_DEVICE_INDEX,
    BOLT_DEVICE_INDICES,
    USAGE_PAGE_BLE,
    USAGE_PAGE_BOLT,
    HidppClient,
    HidppError,
    HidTransport,
)

LOG = logging.getLogger("periph-sync.drivers")


@dataclass
class TargetDeviceInfo:
    target_id: str
    path: str
    name: str
    transport: str
    vid: str
    pid: str
    device_index: int = BLE_DEVICE_INDEX


class TargetDriver(ABC):
    """Abstract driver for any peripheral or output that can be switched to a host slot."""

    def __init__(self, config: TargetDeviceConfig) -> None:
        self.config = config

    @abstractmethod
    def find_device(self) -> Optional[TargetDeviceInfo]:
        """Return device metadata if connected locally, else None."""

    def is_connected(self) -> bool:
        return self.find_device() is not None

    @abstractmethod
    def probe(self) -> Tuple[Optional[TargetDeviceInfo], str]:
        """Probe readiness without changing state. Returns (device, status_msg)."""

    @abstractmethod
    def switch_to_slot(self, target_slot_1based: int) -> bool:
        """Switch this target device to target_slot_1based (1..3)."""


class SignalerDriver(TargetDriver):
    """No-op driver used when running with --role=signaler."""

    def find_device(self) -> Optional[TargetDeviceInfo]:
        return None

    def probe(self) -> Tuple[Optional[TargetDeviceInfo], str]:
        return None, "signaler role active (outbound push disabled)"

    def switch_to_slot(self, target_slot_1based: int) -> bool:
        LOG.info("Signaler mode: skipping push for target '%s' to slot %d.", self.config.id, target_slot_1based)
        return False


class CommandTargetDriver(TargetDriver):
    """Extensible shell-command driver (e.g. ddcutil monitor input, USB KVM CLI)."""

    def find_device(self) -> Optional[TargetDeviceInfo]:
        if not self.config.command_template.strip():
            return None
        return TargetDeviceInfo(
            target_id=self.config.id,
            path="command",
            name=self.config.id,
            transport="command",
            vid="",
            pid="",
            device_index=0,
        )

    def probe(self) -> Tuple[Optional[TargetDeviceInfo], str]:
        dev = self.find_device()
        if not dev:
            return None, "command_template is empty"
        return dev, f"ready (template={self.config.command_template!r})"

    def switch_to_slot(self, target_slot_1based: int) -> bool:
        if not self.config.command_template.strip():
            return False
        rendered = self.config.command_template.format(
            slot=target_slot_1based,
            slot0=target_slot_1based - 1,
        )
        args = shlex.split(rendered)
        res = subprocess.run(args, check=False, capture_output=True, text=True, timeout=5)
        if res.returncode != 0:
            LOG.warning("Command driver '%s' exited %d: %s", self.config.id, res.returncode, res.stderr.strip())
            return False
        LOG.info("Command driver '%s' switched to slot %d.", self.config.id, target_slot_1based)
        return True


def parse_uevent(uevent_path: Path) -> dict[str, str]:
    data: dict[str, str] = {}
    try:
        for line in uevent_path.read_text(encoding="utf-8", errors="replace").splitlines():
            if "=" in line:
                k, v = line.split("=", 1)
                data[k.strip()] = v.strip()
    except OSError:
        pass
    return data


def extract_vid_pid(hid_id: str) -> Tuple[str, str]:
    parts = hid_id.split(":")
    if len(parts) != 3:
        return "", ""
    return parts[1][-4:].lower(), parts[2][-4:].lower()


class _LinuxHidrawTransport(HidTransport):
    def __init__(self, path: str) -> None:
        self.path = path
        self.fd = os.open(path, os.O_RDWR | os.O_NONBLOCK)

    def write(self, data: bytes) -> None:
        os.write(self.fd, data)

    def read(self, timeout_ms: int = 500) -> Optional[bytes]:
        timeout_s = 0.0 if timeout_ms <= 0 else (timeout_ms / 1000.0)
        rlist, _, _ = select.select([self.fd], [], [], timeout_s)
        if not rlist:
            return None
        try:
            return os.read(self.fd, 64)
        except BlockingIOError:
            return None

    def __enter__(self) -> "_LinuxHidrawTransport":
        return self

    def __exit__(self, *_exc: object) -> None:
        os.close(self.fd)


class _HidapiTransport(HidTransport):
    def __init__(self, device_handle: object) -> None:
        self.dev = device_handle

    def write(self, data: bytes) -> None:
        self.dev.write(data)  # type: ignore[attr-defined]

    def read(self, timeout_ms: int = 500) -> Optional[bytes]:
        raw = self.dev.read(64, timeout_ms=timeout_ms)  # type: ignore[attr-defined]
        return bytes(raw) if raw else None


class LogitechHidppDriver(TargetDriver):
    """Cross-platform HID++ 2.0 driver (Linux /dev/hidraw*, macOS/Windows hidapi)."""

    def __init__(self, config: TargetDeviceConfig) -> None:
        super().__init__(config)
        self._feature_cache: Dict[Tuple[str, int], int] = {}

    def _scan_linux(self) -> List[TargetDeviceInfo]:
        ble_vid, ble_pid = self.config.ble_vid_pid.lower().split(":", 1)
        bolt_vid, bolt_pid = self.config.bolt_vid_pid.lower().split(":", 1)

        if self.config.hidraw_path:
            p = Path(self.config.hidraw_path)
            if p.exists():
                t = "bolt" if self.config.preferred_transport == "bolt" else "ble"
                idx = BOLT_DEVICE_INDICES[0] if t == "bolt" else BLE_DEVICE_INDEX
                return [TargetDeviceInfo(self.config.id, str(p), self.config.id, t, ble_vid, ble_pid, idx)]
            return []

        devices: List[TargetDeviceInfo] = []
        sys_hidraw = Path("/sys/class/hidraw")
        if not sys_hidraw.exists():
            return devices

        for entry in sorted(sys_hidraw.iterdir()):
            uevent = parse_uevent(entry / "device" / "uevent")
            vid, pid = extract_vid_pid(uevent.get("HID_ID", ""))
            name = uevent.get("HID_NAME", "")
            dev_path = f"/dev/{entry.name}"

            is_ble = (vid == ble_vid and pid == ble_pid) or (
                vid == "046d" and any(tok.lower() in name.lower() for tok in self.config.name_contains)
            )
            is_bolt = vid == bolt_vid and pid == bolt_pid

            if is_ble and self.config.preferred_transport != "bolt":
                devices.append(TargetDeviceInfo(self.config.id, dev_path, name or self.config.id, "ble", vid, pid, BLE_DEVICE_INDEX))
            elif is_bolt and self.config.preferred_transport != "ble":
                devices.append(TargetDeviceInfo(self.config.id, dev_path, name or "Logi Bolt Receiver", "bolt", vid, pid, BOLT_DEVICE_INDICES[0]))
        return devices

    def _import_hid(self) -> Tuple[Optional[object], str]:
        try:
            import hid  # type: ignore[import-not-found]
            if not hasattr(hid, "device"):
                return None, "incompatible 'hid' (pyhidapi) installed; run 'periph-sync install' to install 'hidapi'"
            return hid, ""
        except Exception as exc:
            return None, f"'hidapi' unavailable ({exc}); run 'periph-sync install' or use --role=signaler"

    def _scan_hidapi(self) -> List[TargetDeviceInfo]:
        hid, _err = self._import_hid()
        if hid is None:
            return []
        ble_vid, ble_pid = (int(x, 16) for x in self.config.ble_vid_pid.split(":", 1))
        bolt_vid, bolt_pid = (int(x, 16) for x in self.config.bolt_vid_pid.split(":", 1))
        devices: List[TargetDeviceInfo] = []
        for info in hid.enumerate():
            vid = info.get("vendor_id", 0)
            pid = info.get("product_id", 0)
            up = info.get("usage_page", 0)
            raw_path = info.get("path", b"")
            path_str = raw_path.decode("utf-8", errors="replace") if isinstance(raw_path, bytes) else str(raw_path)
            if vid == ble_vid and pid == ble_pid and up in (USAGE_PAGE_BLE, 0) and self.config.preferred_transport != "bolt":
                devices.append(TargetDeviceInfo(self.config.id, path_str, info.get("product_string") or self.config.id, "ble", f"{vid:04x}", f"{pid:04x}", BLE_DEVICE_INDEX))
            elif vid == bolt_vid and pid == bolt_pid and up in (USAGE_PAGE_BOLT, 0) and self.config.preferred_transport != "ble":
                devices.append(TargetDeviceInfo(self.config.id, path_str, info.get("product_string") or "Logi Bolt Receiver", "bolt", f"{vid:04x}", f"{pid:04x}", BOLT_DEVICE_INDICES[0]))
        return devices

    def find_device(self) -> Optional[TargetDeviceInfo]:
        system = platform.system().lower()
        devs = self._scan_linux() if system == "linux" else self._scan_hidapi()
        return devs[0] if devs else None

    def _probe_linux(self) -> Tuple[Optional[TargetDeviceInfo], Optional[int], str]:
        devs = self._scan_linux()
        if not devs:
            return None, None, "device not found on /sys/class/hidraw"
        for dev in devs:
            try:
                with _LinuxHidrawTransport(dev.path) as tr:
                    client = HidppClient(tr)
                    indices = [BLE_DEVICE_INDEX] if dev.transport == "ble" else list(BOLT_DEVICE_INDICES)
                    for idx in indices:
                        try:
                            feat = client.discover_change_host_index(idx, timeout_ms=600)
                            dev.device_index = idx
                            return dev, feat, f"ready (0x1814->0x{feat:02X}, {dev.path})"
                        except HidppError:
                            continue
            except PermissionError:
                return dev, None, f"permission denied on {dev.path} (user-space udev TAG+=\"uaccess\" needed)"
            except OSError as exc:
                LOG.debug("HID++ probe error on %s: %s", dev.path, exc)
        return devs[0], None, "detected, but 0x1814 CHANGE_HOST did not respond"

    def _probe_hidapi(self) -> Tuple[Optional[TargetDeviceInfo], Optional[int], str]:
        hid, err = self._import_hid()
        if hid is None:
            return None, None, err
        devs = self._scan_hidapi()
        if not devs:
            return None, None, "device not found via hidapi"
        dev = devs[0]
        handle = hid.device()
        try:
            handle.open_path(dev.path.encode("utf-8"))
            handle.set_nonblocking(1)
            client = HidppClient(_HidapiTransport(handle))
            indices = [BLE_DEVICE_INDEX] if dev.transport == "ble" else list(BOLT_DEVICE_INDICES)
            for idx in indices:
                try:
                    feat = client.discover_change_host_index(idx, timeout_ms=600)
                    dev.device_index = idx
                    return dev, feat, f"ready (0x1814->0x{feat:02X})"
                except HidppError:
                    continue
            return dev, None, "0x1814 did not respond (macOS BLE restriction or Options+ lock)"
        except OSError as exc:
            return dev, None, f"cannot open HID device (check Input Monitoring permission): {exc}"
        finally:
            try:
                handle.close()
            except Exception:
                pass

    def probe(self) -> Tuple[Optional[TargetDeviceInfo], str]:
        system = platform.system().lower()
        dev, _feat, msg = self._probe_linux() if system == "linux" else self._probe_hidapi()
        return dev, msg

    def switch_to_slot(self, target_slot_1based: int) -> bool:
        system = platform.system().lower()
        if system == "linux":
            devs = self._scan_linux()
            if not devs:
                LOG.warning("Cannot switch '%s' to slot %d: device not found", self.config.id, target_slot_1based)
                return False
            for dev in devs:
                try:
                    with _LinuxHidrawTransport(dev.path) as tr:
                        client = HidppClient(tr)
                        indices = [BLE_DEVICE_INDEX] if dev.transport == "ble" else list(BOLT_DEVICE_INDICES)
                        for idx in indices:
                            cache_key = (dev.path, idx)
                            cached_feat = self._feature_cache.get(cache_key)
                            if cached_feat is not None:
                                try:
                                    client.switch_host_with_index(idx, cached_feat, target_slot_1based)
                                    LOG.info("Pushed '%s' (%s, cached feat 0x%02X) to slot %d.", dev.name, dev.path, cached_feat, target_slot_1based)
                                    return True
                                except (OSError, HidppError):
                                    self._feature_cache.pop(cache_key, None)
                            try:
                                feat = client.switch_host(idx, target_slot_1based)
                                self._feature_cache[cache_key] = feat
                                LOG.info("Pushed '%s' (%s, feat 0x%02X) to slot %d.", dev.name, dev.path, feat, target_slot_1based)
                                return True
                            except HidppError:
                                continue
                except PermissionError:
                    LOG.warning("Permission denied on %s (user-space udev TAG+=\"uaccess\" needed)", dev.path)
                    return False
                except OSError as exc:
                    LOG.debug("Failed switching '%s' on %s: %s", dev.name, dev.path, exc)
            return False

        dev, feat, msg = self._probe_hidapi()
        if not dev or feat is None:
            LOG.warning("Cannot switch '%s' to slot %d: %s", self.config.id, target_slot_1based, msg)
            return False

        hid, err = self._import_hid()
        if hid is None:
            LOG.warning("Cannot switch '%s': %s", self.config.id, err)
            return False
        handle = hid.device()
        try:
            handle.open_path(dev.path.encode("utf-8"))
            handle.set_nonblocking(1)
            HidppClient(_HidapiTransport(handle)).switch_host_with_index(dev.device_index, feat, target_slot_1based)
            LOG.info("Pushed '%s' to slot %d.", dev.name, target_slot_1based)
            return True
        except (OSError, HidppError) as exc:
            LOG.error("Failed switching '%s': %s", dev.name, exc)
            return False
        finally:
            try:
                handle.close()
            except Exception:
                pass


DRIVER_REGISTRY: Dict[str, Callable[[TargetDeviceConfig], TargetDriver]] = {
    "logitech-hidpp20": LogitechHidppDriver,
    "command": CommandTargetDriver,
    "signaler": SignalerDriver,
}


class MultiTargetController:
    """Orchestrates one or more extensible TargetDriver instances."""

    def __init__(self, drivers: List[TargetDriver]) -> None:
        self.drivers = drivers

    def is_connected(self) -> bool:
        return any(d.is_connected() for d in self.drivers)

    def probe_all(self) -> List[Tuple[str, Optional[TargetDeviceInfo], str]]:
        return [(d.config.id, *d.probe()) for d in self.drivers]

    def switch_to_slot(self, target_slot_1based: int) -> bool:
        any_ok = False
        for drv in self.drivers:
            if drv.is_connected() and drv.switch_to_slot(target_slot_1based):
                any_ok = True
        return any_ok


def create_target_controller(
    targets: List[TargetDeviceConfig],
    role: str = "full",
) -> MultiTargetController:
    """Build MultiTargetController from configured [[targets]] using DRIVER_REGISTRY."""
    drivers: List[TargetDriver] = []
    for tcfg in targets:
        if role == "signaler":
            drivers.append(SignalerDriver(tcfg))
            continue
        factory = DRIVER_REGISTRY.get(tcfg.driver)
        if factory is None:
            raise ValueError(f"Unknown target driver: {tcfg.driver!r}")
        drivers.append(factory(tcfg))
    return MultiTargetController(drivers)
