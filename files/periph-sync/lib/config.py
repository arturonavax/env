"""Configuration schema and TOML loader for periph-sync."""

from __future__ import annotations

import os
import platform
import tomllib
from dataclasses import dataclass, field
from pathlib import Path
from typing import List, Optional


@dataclass
class HostConfig:
    slot: int = 1
    role: str = "full"  # "full" | "signaler"
    listen_host: str = "127.0.0.1"
    listen_port: int = 47891
    shared_secret: str = "CHANGE_ME_GENERATE_WITH_OPENSSL_RAND_HEX_32"
    allowed_ips: List[str] = field(default_factory=list)
    cooldown_ms: int = 2000
    enable_disconnect_fallback: bool = True
    fallback_target_slot: int = 2
    disconnect_grace_ms: int = 600
    peer_ping_timeout_ms: int = 150
    replay_window_sec: int = 30


def is_secret_strong(secret: str) -> bool:
    """Return True iff secret is >= 32 chars and not a placeholder."""
    s = secret.strip()
    return len(s) >= 32 and not s.upper().startswith("CHANGE_ME")


@dataclass
class PeerConfig:
    slot: int
    name: str
    address: str
    port: int = 47891


@dataclass
class TriggerDeviceConfig:
    id: str = "primary-keyboard"
    name_contains: List[str] = field(default_factory=lambda: ["Keychron"])
    vid_pid_allowlist: List[str] = field(
        default_factory=lambda: ["05ac:024f", "05ac:0250", "3434:*"]
    )


@dataclass
class TargetDeviceConfig:
    id: str = "primary-mouse"
    driver: str = "logitech-hidpp20"  # "logitech-hidpp20" | "command" | "signaler"
    name_contains: List[str] = field(default_factory=lambda: ["MX Master", "Logitech"])
    ble_vid_pid: str = "046d:b034"
    bolt_vid_pid: str = "046d:c548"
    preferred_transport: str = "auto"  # "auto" | "ble" | "bolt"
    hidraw_path: str = ""
    command_template: str = ""  # Used by "command" driver, e.g. "my-kvm switch {slot}"


@dataclass
class AppConfig:
    host: HostConfig = field(default_factory=HostConfig)
    peers: List[PeerConfig] = field(default_factory=list)
    triggers: List[TriggerDeviceConfig] = field(
        default_factory=lambda: [TriggerDeviceConfig()]
    )
    targets: List[TargetDeviceConfig] = field(
        default_factory=lambda: [TargetDeviceConfig()]
    )


def default_config_path() -> Path:
    """Return platform-standard user-space config.toml path."""
    system = platform.system().lower()
    if system == "windows":
        base = Path(os.environ.get("APPDATA", Path.home() / "AppData" / "Roaming"))
        return base / "periph-sync" / "config.toml"
    xdg = os.environ.get("XDG_CONFIG_HOME")
    base = Path(xdg) if xdg else (Path.home() / ".config")
    return base / "periph-sync" / "config.toml"


def validate_config(cfg: AppConfig) -> None:
    """Validate configuration bounds deterministically; raise ValueError on invalid values."""
    if cfg.host.slot not in (1, 2, 3):
        raise ValueError(f"host.slot must be 1, 2, or 3 (got {cfg.host.slot})")
    if cfg.host.fallback_target_slot not in (1, 2, 3):
        raise ValueError(
            f"host.fallback_target_slot must be 1, 2, or 3 (got {cfg.host.fallback_target_slot})"
        )
    if cfg.host.role not in ("full", "signaler"):
        raise ValueError(f"host.role must be 'full' or 'signaler' (got {cfg.host.role!r})")
    if not 1 <= cfg.host.listen_port <= 65535:
        raise ValueError(f"host.listen_port must be 1..65535 (got {cfg.host.listen_port})")
    if cfg.host.cooldown_ms < 0:
        raise ValueError(f"host.cooldown_ms must be >= 0 (got {cfg.host.cooldown_ms})")
    if cfg.host.disconnect_grace_ms < 50:
        raise ValueError(
            f"host.disconnect_grace_ms must be >= 50 (got {cfg.host.disconnect_grace_ms})"
        )
    if cfg.host.peer_ping_timeout_ms < 20:
        raise ValueError(
            f"host.peer_ping_timeout_ms must be >= 20 (got {cfg.host.peer_ping_timeout_ms})"
        )
    if cfg.host.replay_window_sec < 5:
        raise ValueError(
            f"host.replay_window_sec must be >= 5 (got {cfg.host.replay_window_sec})"
        )
    for peer in cfg.peers:
        if peer.slot not in (1, 2, 3):
            raise ValueError(f"peer '{peer.name}' slot must be 1, 2, or 3 (got {peer.slot})")
        if not 1 <= peer.port <= 65535:
            raise ValueError(f"peer '{peer.name}' port must be 1..65535 (got {peer.port})")


def load_config(path: Optional[Path] = None) -> AppConfig:
    """Load TOML configuration from disk, falling back to safe defaults if missing."""
    target = path or default_config_path()
    if not target.exists():
        cfg = AppConfig()
        validate_config(cfg)
        return cfg

    raw = tomllib.loads(target.read_text(encoding="utf-8"))
    cfg = AppConfig()

    if "host" in raw and isinstance(raw["host"], dict):
        h = raw["host"]
        cfg.host = HostConfig(
            slot=int(h.get("slot", cfg.host.slot)),
            role=str(h.get("role", cfg.host.role)),
            listen_host=str(h.get("listen_host", cfg.host.listen_host)),
            listen_port=int(h.get("listen_port", cfg.host.listen_port)),
            shared_secret=str(h.get("shared_secret", cfg.host.shared_secret)),
            allowed_ips=[str(ip) for ip in h.get("allowed_ips", [])],
            cooldown_ms=int(h.get("cooldown_ms", cfg.host.cooldown_ms)),
            enable_disconnect_fallback=bool(
                h.get("enable_disconnect_fallback", cfg.host.enable_disconnect_fallback)
            ),
            fallback_target_slot=int(
                h.get("fallback_target_slot", cfg.host.fallback_target_slot)
            ),
            disconnect_grace_ms=int(
                h.get("disconnect_grace_ms", cfg.host.disconnect_grace_ms)
            ),
            peer_ping_timeout_ms=int(
                h.get("peer_ping_timeout_ms", cfg.host.peer_ping_timeout_ms)
            ),
            replay_window_sec=int(
                h.get("replay_window_sec", cfg.host.replay_window_sec)
            ),
        )

    for p in raw.get("peers", []):
        if isinstance(p, dict) and p.get("address"):
            cfg.peers.append(
                PeerConfig(
                    slot=int(p["slot"]),
                    name=str(p.get("name", f"peer-{p['slot']}")),
                    address=str(p["address"]),
                    port=int(p.get("port", 47891)),
                )
            )

    raw_triggers = raw.get("triggers", [])
    if isinstance(raw_triggers, list) and raw_triggers:
        cfg.triggers = [
            TriggerDeviceConfig(
                id=str(t.get("id", f"trigger-{idx}")),
                name_contains=list(t.get("name_contains", [])),
                vid_pid_allowlist=list(t.get("vid_pid_allowlist", [])),
            )
            for idx, t in enumerate(raw_triggers, 1)
            if isinstance(t, dict)
        ]

    raw_targets = raw.get("targets", [])
    if isinstance(raw_targets, list) and raw_targets:
        cfg.targets = [
            TargetDeviceConfig(
                id=str(t.get("id", f"target-{idx}")),
                driver=str(t.get("driver", "logitech-hidpp20")),
                name_contains=list(t.get("name_contains", [])),
                ble_vid_pid=str(t.get("ble_vid_pid", "046d:b034")),
                bolt_vid_pid=str(t.get("bolt_vid_pid", "046d:c548")),
                preferred_transport=str(t.get("preferred_transport", "auto")),
                hidraw_path=str(t.get("hidraw_path", "")),
                command_template=str(t.get("command_template", "")),
            )
            for idx, t in enumerate(raw_targets, 1)
            if isinstance(t, dict)
        ]

    validate_config(cfg)
    return cfg
