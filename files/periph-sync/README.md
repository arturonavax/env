# `periph-sync`

Universal, extensible, **100% user-space (zero `sudo`)** peripheral channel sync daemon and CLI.

When any configured **trigger** device (e.g., a multi-host Bluetooth keyboard) switches to a new host, `periph-sync` coordinates across your machines (over LAN/VPN with HMAC-SHA256) and pushes all locally connected **target** devices (e.g., a Logitech MX Master 3S via HID++ 2.0 `0x1814`, or custom DDC/CI / USB KVM commands) to the same slot.

## Quick Start (Zero `sudo`)

```bash
# 1. Inspect detected triggers, targets, and permissions
periph-sync doctor

# 2. Install & start user-space background service (systemd --user / launchd / Task Scheduler)
periph-sync install

# 3. Check service status or reload config after editing config.toml
periph-sync status
periph-sync restart
```

## Disable or Uninstall

```bash
# Temporarily stop and disable background service (keeps config.toml)
periph-sync disable

# Completely remove user service files (add --purge-config to also delete config.toml)
periph-sync uninstall
periph-sync uninstall --purge-config
```

## Extending to Other Devices

Add any number of `[[triggers]]` and `[[targets]]` in `~/.config/periph-sync/config.toml`:

- **`logitech-hidpp20` driver:** Supports any Logitech HID++ 2.0 device with `CHANGE_HOST` (`0x1814`) over BLE (`0xFF43`) or Logi Bolt (`0xFF00`).
- **`command` driver:** Runs any user-space CLI command with `{slot}` (1-based) and `{slot0}` (0-based) placeholders (for example, `ddcutil setvcp 60 {slot}` to switch a monitor input).
- **`signaler` role (`--role=signaler`):** Use on hosts where outbound HID++ writes are blocked (e.g., macOS BLE without Logi Bolt); that host emits signed `connect_push` events while Linux/Windows pushes the target peripherals.

## Security Model

- **Zero-PII defaults:** Never commit `~/.config/periph-sync/config.toml`. The daemon enforces `0600` permissions on `config.toml` on POSIX.
- **Fail-closed networking:** `listen_host` defaults to `127.0.0.1`. Non-loopback peer sync is refused unless `shared_secret` is `>= 32` characters (generate with `openssl rand -hex 32`).
- **Source IP allowlist & rate limit:** Only IPs declared in `[[peers]]` (or `host.allowed_ips`) are accepted; all other source IPs, datagrams `> 1024` bytes, or bursts `> 15 pkt/s` are dropped before parsing.
- **Authenticated & replay-proof:** Every UDP packet (`v=1`) is signed with HMAC-SHA256, checked against `replay_window_sec` (`30s`), and deduplicated by `event_id`.
- **Transport confidentiality:** Use Tailscale or WireGuard IPs in `listen_host` and `[[peers]]` when syncing across untrusted networks.

For AI-agent installation and zero-`sudo` platform notes, see [AGENTS.md](AGENTS.md).

## Linux Non-Root `hidraw` Access

To allow `periph-sync` to send HID++ 2.0 `CHANGE_HOST` reports over both Bluetooth (`uhid`) and USB (`Logi Bolt`) without `sudo` (file prefix `< 73` is required so systemd's `73-seat-late.rules` applies the `uaccess` ACL):

```udev
# /etc/udev/rules.d/70-logitech-hidraw-uaccess.rules
KERNEL=="hidraw*", KERNELS=="0005:046D:*", MODE="0660", TAG+="uaccess"
KERNEL=="hidraw*", ATTRS{idVendor}=="046d", MODE="0660", TAG+="uaccess"
```
