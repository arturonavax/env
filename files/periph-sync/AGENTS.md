# AI Agent Playbook — `periph-sync`

This guide gives any local AI agent deterministic, **zero-`sudo`** instructions to install, configure, verify, disable, or uninstall `periph-sync` on **macOS**, **Linux**, and **Windows**.

---

## 1. Non-Negotiable Privacy & Security Rules

1. **Zero PII / Hardware Identifiers in Git:** Never commit real Bluetooth MAC addresses, real LAN/VPN IPs, hostnames, emails, or `shared_secret` values into `env` or any git repository. All real host data lives exclusively in the user's local `config.toml` (`~/.config/periph-sync/config.toml` on POSIX, `%APPDATA%\periph-sync\config.toml` on Windows).
2. **Restrictive File Permissions:** On POSIX (`macOS` / `Linux`), always enforce `chmod 600` on `config.toml` so `shared_secret` is readable only by the owning user.
3. **Fail-Closed Network Policy:**
   - Default `listen_host` is `"127.0.0.1"`. Only change it to a specific LAN or VPN (Tailscale/WireGuard) interface IP when configuring `[[peers]]`.
   - `shared_secret` **must** be at least 32 characters (generate with `openssl rand -hex 32`). `PeerTransport` refuses non-loopback networking if `shared_secret` is weak or still `CHANGE_ME...`.
   - `PeerTransport` automatically drops UDP packets from any source IP not listed in `[[peers]]` or `host.allowed_ips`, rejects datagrams `> 1024` bytes, rate-limits per IP (`15 pkt/s`), and enforces HMAC-SHA256 + `replay_window_sec` (`30s`) + `event_id` deduplication.
   - For confidentiality over untrusted Wi-Fi, prefer **Tailscale / WireGuard** IPs in `listen_host` and `[[peers]]` (events carry only slot numbers and trigger IDs, never keystrokes or credentials).

---

## 2. User-Space Installation (Zero `sudo` / Zero Admin)

### A. Standalone / Manual Install (works on restricted macOS, Linux, Windows)

1. Copy `files/periph-sync/periph-sync` to `~/.local/bin/periph-sync` (`chmod 755`).
2. Copy `files/periph-sync/lib/` to `~/.local/lib/periph-sync/`.
3. Run:
   ```bash
   ~/.local/bin/periph-sync install
   ```
   This idempotently creates `~/.config/periph-sync/config.toml` (`0600`) if missing, writes the user-level service (`LaunchAgent` on macOS, `systemd --user` on Linux, Scheduled Task on Windows), and starts it without `sudo`.

### B. Configuring Two or More Hosts

On **each** machine, edit `~/.config/periph-sync/config.toml` (`chmod 600`):
1. Set `host.slot` (`1`, `2`, or `3`) to match the Bluetooth/Bolt channel assigned to that machine.
2. Set `host.listen_host` to that machine's Tailscale/WireGuard or static LAN IP.
3. Set the **exact same** `host.shared_secret` (`openssl rand -hex 32`) on every machine.
4. Add `[[peers]]` entries pointing to the other machines' slots and IPs.
5. Restart the user service (`launchctl kickstart -k gui/$(id -u)/com.periph-sync.agent` on macOS, `systemctl --user restart periph-sync.service` on Linux).

---

## 3. Platform-Specific Zero-`sudo` Realities

- **macOS (restricted MacBook, no `sudo`):**
  - `periph-sync` installs and runs 100% without `sudo` via `~/Library/LaunchAgents/com.periph-sync.agent.plist`.
  - Keyboard attach/detach detection via `ioreg -r -c IOHIDDevice -l` works without `sudo`.
  - **Outbound target push (`MX Master 3S`) on macOS:**
    - If macOS grants *Input Monitoring* and allows HID++ writes (most reliable with a **Logi Bolt USB** receiver + `periph-sync install`, which installs `hidapi` in `~/.local/lib/periph-sync/.venv`), `role = "full"` works without `sudo`.
    - If corporate MDM/macOS blocks *Input Monitoring* or BLE HID++ writes, set `role = "signaler"` in `[host]` (or run with `--role=signaler`). macOS will still emit signed `connect_push` UDP packets when the trigger attaches so Linux/Windows pushes the target devices, and **no `sudo` is ever required**.
- **Linux:**
  - Running `periph-sync` as `systemd --user` requires zero `sudo`.
  - **One-time kernel prerequisite:** Linux defaults `/dev/hidraw*` to `0600 root:root`. Without a `udev` `TAG+="uaccess"` rule (`/etc/udev/rules.d/70-logitech-hidraw-uaccess.rules`), non-root user-space processes cannot write HID++ 2.0 reports to `/dev/hidraw*`. On managed Linux hosts where `sudo` is unavailable, Linux can still operate in `role = "signaler"` mode.
- **Windows:**
  - Installs as a user-level Scheduled Task (`PeriphSync`) with zero admin rights; `periph-sync install` bootstraps `hidapi` in `%APPDATA%\periph-sync\.venv` for HID++ 2.0 target pushes.

---

## 4. Verification & Lifecycle Commands

```bash
periph-sync doctor      # Inspect triggers, targets, config permissions (0600), and secret strength
periph-sync status      # Check user-space service state
periph-sync switch 2    # Manually push connected target devices to slot 2
periph-sync disable     # Stop and disable service while keeping config.toml
periph-sync uninstall   # Remove user service (add --purge-config to also delete config.toml)
```
