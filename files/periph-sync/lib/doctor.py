"""Diagnostic suite (`periph-sync doctor`)."""

from __future__ import annotations

import os
import platform
from pathlib import Path

from .config import AppConfig, default_config_path, is_secret_strong
from .drivers import create_target_controller
from .lifecycle import service_status
from .peer import PeerTransport
from .watcher import create_peripheral_watcher


def run_doctor(cfg: AppConfig, config_path: Path | None = None) -> int:
    """Print cross-platform user-space diagnostics for triggers, targets, and service."""
    system = platform.system().lower()
    cpath = config_path or default_config_path()

    print("=== periph-sync doctor ===")
    print(f"OS:           {platform.system()} ({platform.machine()})")
    print(f"Config:       {cpath} ({'found' if cpath.exists() else 'using defaults'})")
    print(f"Host slot:    {cfg.host.slot} (role={cfg.host.role}, bind={cfg.host.listen_host}:{cfg.host.listen_port}, peers={len(cfg.peers)})")
    print(f"Service:      {service_status()}")

    if os.name == "posix" and cpath.exists():
        mode = cpath.stat().st_mode & 0o777
        if mode & 0o077:
            print(f"Security:     WARNING config permissions {oct(mode)} too open; run: chmod 600 {cpath}")
        else:
            print(f"Security:     config permissions OK ({oct(mode)})")
    if cfg.peers and not is_secret_strong(cfg.host.shared_secret):
        print("Security:     WARNING weak/placeholder shared_secret with peers configured; set 'openssl rand -hex 32'")

    if not cfg.peers:
        print("Peers:        none configured (standalone mode)")
    else:
        pt = PeerTransport(cfg.host, cfg.peers, on_connect_push=lambda _m: None)
        for peer in cfg.peers:
            status, detail = pt.probe_peer(peer, timeout_ms=500)
            print(f"Peer [{peer.name} slot={peer.slot}]: {status.upper()} ({detail})")

    watcher = create_peripheral_watcher(cfg.triggers)
    ev = watcher.detect_current()
    if ev:
        print(f"Trigger:      DETECTED [{ev.trigger_id}] {ev.device_name} (vid={ev.vid}, pid={ev.pid}, bus={ev.bus})")
    else:
        print(f"Trigger:      NOT DETECTED (configured triggers: {[t.id for t in cfg.triggers]})")

    targets = create_target_controller(cfg.targets, role=cfg.host.role)
    for target_id, dev, msg in targets.probe_all():
        if dev:
            perm = ""
            if system == "linux" and dev.path.startswith("/dev/hidraw"):
                rw = os.access(dev.path, os.R_OK | os.W_OK)
                perm = f", rw={'OK' if rw else 'DENIED'}"
            print(f"Target [{target_id}]: {dev.name} ({dev.transport}) -> {msg}{perm}")
        else:
            print(f"Target [{target_id}]: NOT READY ({msg})")

    if system == "darwin":
        print("macOS note:   Grant Input Monitoring to terminal/python; use Logi Bolt or --role=signaler if BLE writes are blocked.")

    return 0
