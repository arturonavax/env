"""Device-agnostic cross-platform trigger peripheral attach/detach watcher."""

from __future__ import annotations

import logging
import platform
import re
import select
import shutil
import subprocess
import threading
import time
from abc import ABC, abstractmethod
from dataclasses import dataclass
from pathlib import Path
from typing import Callable, List, Optional

from .config import TriggerDeviceConfig
from .drivers import extract_vid_pid, parse_uevent

LOG = logging.getLogger("periph-sync.watcher")


@dataclass
class TriggerEvent:
    kind: str  # "connected" | "disconnected"
    trigger_id: str
    device_name: str
    vid: str
    pid: str
    bus: str
    ts: float


class PeripheralWatcher(ABC):
    """Abstract watcher emitting connect/disconnect events for configured triggers."""

    @abstractmethod
    def detect_current(self) -> Optional[TriggerEvent]:
        """Return TriggerEvent('connected', ...) if any configured trigger is attached."""

    def is_connected(self) -> bool:
        return self.detect_current() is not None

    @abstractmethod
    def watch(
        self,
        callback: Callable[[TriggerEvent], None],
        stop_event: threading.Event,
    ) -> None:
        """Block until stop_event is set, invoking callback on state transitions."""


def _matches_any_trigger(
    name: str,
    vid: str,
    pid: str,
    triggers: List[TriggerDeviceConfig],
) -> Optional[TriggerDeviceConfig]:
    for trig in triggers:
        if name:
            low = name.lower()
            if any(tok.lower() in low for tok in trig.name_contains):
                return trig
        if vid and pid:
            vp = f"{vid.lower()}:{pid.lower()}"
            for pat in trig.vid_pid_allowlist:
                p = pat.lower()
                if p == vp or (p.endswith(":*") and p.split(":", 1)[0] == vid.lower()):
                    return trig
    return None


class LinuxHidrawWatcher(PeripheralWatcher):
    def __init__(self, triggers: List[TriggerDeviceConfig], poll_interval_s: float = 0.25) -> None:
        self.triggers = triggers
        self.poll_interval_s = poll_interval_s

    def detect_current(self) -> Optional[TriggerEvent]:
        sys_hidraw = Path("/sys/class/hidraw")
        if not sys_hidraw.exists():
            return None
        for entry in sorted(sys_hidraw.iterdir()):
            uevent = parse_uevent(entry / "device" / "uevent")
            hid_id = uevent.get("HID_ID", "")
            vid, pid = extract_vid_pid(hid_id)
            bus = hid_id.split(":", 1)[0] if ":" in hid_id else ""
            name = uevent.get("HID_NAME", "")
            matched = _matches_any_trigger(name, vid, pid, self.triggers)
            if matched is not None:
                return TriggerEvent(
                    kind="connected",
                    trigger_id=matched.id,
                    device_name=name or matched.id,
                    vid=vid,
                    pid=pid,
                    bus=bus,
                    ts=time.time(),
                )
        return None

    def _poll_loop(self, callback: Callable[[TriggerEvent], None], stop_event: threading.Event) -> None:
        prev = self.detect_current()
        while not stop_event.wait(self.poll_interval_s):
            curr = self.detect_current()
            if prev is None and curr is not None:
                callback(curr)
            elif prev is not None and curr is None:
                callback(
                    TriggerEvent(
                        kind="disconnected",
                        trigger_id=prev.trigger_id,
                        device_name=prev.device_name,
                        vid=prev.vid,
                        pid=prev.pid,
                        bus=prev.bus,
                        ts=time.time(),
                    )
                )
            prev = curr

    def watch(self, callback: Callable[[TriggerEvent], None], stop_event: threading.Event) -> None:
        if not shutil.which("udevadm"):
            self._poll_loop(callback, stop_event)
            return

        prev = self.detect_current()
        proc = subprocess.Popen(
            ["udevadm", "monitor", "--udev", "--subsystem-match=hidraw"],
            stdout=subprocess.PIPE,
            stderr=subprocess.DEVNULL,
            text=True,
        )
        udev_died = False
        try:
            assert proc.stdout is not None
            while not stop_event.is_set():
                rlist, _, _ = select.select([proc.stdout], [], [], 0.25)
                if not rlist:
                    if proc.poll() is not None:
                        udev_died = True
                        break
                    continue
                line = proc.stdout.readline()
                if not line:
                    if proc.poll() is not None:
                        udev_died = True
                        break
                    continue
                if "UDEV" not in line:
                    continue
                curr = self.detect_current()
                if prev is None and curr is not None:
                    callback(curr)
                    prev = curr
                elif prev is not None and curr is None:
                    callback(
                        TriggerEvent(
                            kind="disconnected",
                            trigger_id=prev.trigger_id,
                            device_name=prev.device_name,
                            vid=prev.vid,
                            pid=prev.pid,
                            bus=prev.bus,
                            ts=time.time(),
                        )
                    )
                    prev = None
        finally:
            proc.terminate()
            try:
                proc.wait(timeout=2)
            except subprocess.TimeoutExpired:
                proc.kill()

        if udev_died and not stop_event.is_set():
            LOG.warning("udevadm monitor exited unexpectedly; falling back to polling loop.")
            self._poll_loop(callback, stop_event)


class MacOSIOKitWatcher(PeripheralWatcher):
    def __init__(self, triggers: List[TriggerDeviceConfig], poll_interval_s: float = 0.35) -> None:
        self.triggers = triggers
        self.poll_interval_s = poll_interval_s

    def detect_current(self) -> Optional[TriggerEvent]:
        try:
            out = subprocess.check_output(
                ["ioreg", "-r", "-c", "IOHIDDevice", "-l"],
                text=True,
                stderr=subprocess.DEVNULL,
                timeout=3,
            )
        except (OSError, subprocess.SubprocessError):
            return None

        for blk in out.split("+-o "):
            prod_m = re.search(r'"Product"\s*=\s*"([^"]+)"', blk)
            vid_m = re.search(r'"VendorID"\s*=\s*(\d+)', blk)
            pid_m = re.search(r'"ProductID"\s*=\s*(\d+)', blk)
            name = prod_m.group(1) if prod_m else ""
            vid = f"{int(vid_m.group(1)):04x}" if vid_m else ""
            pid = f"{int(pid_m.group(1)):04x}" if pid_m else ""
            matched = _matches_any_trigger(name, vid, pid, self.triggers)
            if matched is not None:
                return TriggerEvent(
                    kind="connected",
                    trigger_id=matched.id,
                    device_name=name or matched.id,
                    vid=vid,
                    pid=pid,
                    bus="iokit",
                    ts=time.time(),
                )
        return None

    def watch(self, callback: Callable[[TriggerEvent], None], stop_event: threading.Event) -> None:
        prev = self.detect_current()
        while not stop_event.wait(self.poll_interval_s):
            curr = self.detect_current()
            if prev is None and curr is not None:
                callback(curr)
            elif prev is not None and curr is None:
                callback(
                    TriggerEvent(
                        kind="disconnected",
                        trigger_id=prev.trigger_id,
                        device_name=prev.device_name,
                        vid=prev.vid,
                        pid=prev.pid,
                        bus=prev.bus,
                        ts=time.time(),
                    )
                )
            prev = curr


class WindowsHidWatcher(PeripheralWatcher):
    def __init__(self, triggers: List[TriggerDeviceConfig], poll_interval_s: float = 0.5) -> None:
        self.triggers = triggers
        self.poll_interval_s = poll_interval_s

    def detect_current(self) -> Optional[TriggerEvent]:
        cmd = [
            "powershell",
            "-NoProfile",
            "-Command",
            "Get-PnpDevice -Class HIDClass -Status OK | Select-Object -Property FriendlyName,InstanceId | ConvertTo-Csv -NoTypeInformation",
        ]
        try:
            out = subprocess.check_output(cmd, text=True, stderr=subprocess.DEVNULL, timeout=4)
        except (OSError, subprocess.SubprocessError):
            return None

        for line in out.splitlines()[1:]:
            m = re.search(r"VID_([0-9A-Fa-f]{4})&PID_([0-9A-Fa-f]{4})", line)
            vid = m.group(1).lower() if m else ""
            pid = m.group(2).lower() if m else ""
            name = line.split(",")[0].strip('"')
            matched = _matches_any_trigger(name, vid, pid, self.triggers)
            if matched is not None:
                return TriggerEvent(
                    kind="connected",
                    trigger_id=matched.id,
                    device_name=name or matched.id,
                    vid=vid,
                    pid=pid,
                    bus="winhid",
                    ts=time.time(),
                )
        return None

    def watch(self, callback: Callable[[TriggerEvent], None], stop_event: threading.Event) -> None:
        prev = self.detect_current()
        while not stop_event.wait(self.poll_interval_s):
            curr = self.detect_current()
            if prev is None and curr is not None:
                callback(curr)
            elif prev is not None and curr is None:
                callback(
                    TriggerEvent(
                        kind="disconnected",
                        trigger_id=prev.trigger_id,
                        device_name=prev.device_name,
                        vid=prev.vid,
                        pid=prev.pid,
                        bus=prev.bus,
                        ts=time.time(),
                    )
                )
            prev = curr


def create_peripheral_watcher(triggers: List[TriggerDeviceConfig]) -> PeripheralWatcher:
    system = platform.system().lower()
    if system == "linux":
        return LinuxHidrawWatcher(triggers)
    if system == "darwin":
        return MacOSIOKitWatcher(triggers)
    return WindowsHidWatcher(triggers)
