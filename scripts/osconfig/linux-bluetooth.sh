#!/usr/bin/env bash
# ==============================================================================
# Linux Bluetooth System Configuration (BlueZ + PipeWire)
# ==============================================================================
# Idempotently configures generic Linux Bluetooth settings for dual-mode HID
# peripherals (keyboards/mice) and multi-profile A2DP/HFP audio:
#   - Installs bluez, libspa-0.2-bluetooth, and blueman on Debian/Ubuntu if missing
#   - Cleans misplaced FastConnectable under [AdvMon] in /etc/bluetooth/main.conf
#   - Enables ControllerMode=dual, MultiProfile=multiple, FastConnectable=true,
#     Experimental=true, AutoEnable=true, ReconnectAttempts=7, ResumeDelay=2
#   - Unblocks Bluetooth via rfkill and ensures bluetooth.service is enabled
# ==============================================================================

set -euo pipefail

NO_SUDO=0
for arg in "$@"; do
    case "$arg" in
        --no-sudo) NO_SUDO=1 ;;
    esac
done

if [ "$NO_SUDO" -eq 1 ] && [ "$(id -u)" -ne 0 ]; then
    echo "    ℹ linux-bluetooth-osconfig: skipping privileged BlueZ configuration (--no-sudo)."
    exit 0
fi

if [ "$(id -u)" -eq 0 ]; then
    SUDO=""
else
    SUDO="sudo"
fi

# Guard: skip cleanly on headless/VM hosts without Bluetooth hardware or stack
if [ ! -d /sys/class/bluetooth ] && ! command -v bluetoothd >/dev/null 2>&1 && [ ! -d /etc/bluetooth ]; then
    echo "    ℹ No Bluetooth hardware or BlueZ stack detected. Skipping."
    exit 0
fi

echo "==> [Linux OSConfig] Configuring generic BlueZ + PipeWire Bluetooth..."

# 1. Install BlueZ, PipeWire Bluetooth SPA plugin, and Blueman on Debian/Ubuntu
if command -v apt-get >/dev/null 2>&1; then
    MISSING_PKGS=()
    for pkg in bluez libspa-0.2-bluetooth blueman; do
        if ! dpkg -s "$pkg" >/dev/null 2>&1 || ! dpkg -s "$pkg" 2>/dev/null | grep -q "Status: install ok installed"; then
            MISSING_PKGS+=("$pkg")
        fi
    done
    if [ "${#MISSING_PKGS[@]}" -gt 0 ]; then
        echo "    --> Installing missing packages: ${MISSING_PKGS[*]}..."
        $SUDO apt-get update -qq
        $SUDO apt-get install -y "${MISSING_PKGS[@]}"
    fi
fi

# 2. Tune /etc/bluetooth/main.conf (section-aware, preserving comments)
BLUEZ_CONF="/etc/bluetooth/main.conf"
CHANGED=0
if [ -d /etc/bluetooth ]; then
    echo "    --> Tuning $BLUEZ_CONF for dual-mode HID + multi-profile audio..."
    PY_OUT="$($SUDO python3 - "$BLUEZ_CONF" <<'PYEOF'
import re
import sys
from pathlib import Path

conf_path = Path(sys.argv[1])
text = conf_path.read_text(encoding="utf-8") if conf_path.exists() else ""
lines = text.splitlines()

desired = {
    "General": [
        ("ControllerMode", "dual"),
        ("MultiProfile", "multiple"),
        ("FastConnectable", "true"),
        ("Experimental", "true"),
    ],
    "Policy": [
        ("AutoEnable", "true"),
        ("ReconnectAttempts", "7"),
        ("ReconnectIntervals", "1,2,4,8,16,32,64"),
        ("ResumeDelay", "2"),
    ],
}

section_re = re.compile(r"^\s*\[([^\]]+)\]\s*$")
kv_re = re.compile(r"^(\s*)([A-Za-z0-9_]+)\s*=")

sections = []
cur_name = None
cur_lines = []
for line in lines:
    m = section_re.match(line)
    if m:
        sections.append((cur_name, cur_lines))
        cur_name = m.group(1).strip()
        cur_lines = [line]
    else:
        cur_lines.append(line)
sections.append((cur_name, cur_lines))

seen_sections = set()
new_sections = []

for sec_name, sec_lines in sections:
    if sec_name is None:
        new_sections.append((sec_name, sec_lines))
        continue

    seen_sections.add(sec_name)
    updated_lines = []
    sec_desired = dict(desired.get(sec_name, []))
    found_keys = set()

    for line in sec_lines:
        m = kv_re.match(line)
        if m:
            key = m.group(2)
            # Strip misplaced FastConnectable from AdvMon
            if sec_name == "AdvMon" and key == "FastConnectable":
                continue
            if key in sec_desired:
                if key not in found_keys:
                    updated_lines.append(f"{key} = {sec_desired[key]}")
                    found_keys.add(key)
                continue
        updated_lines.append(line)

    for key, val in desired.get(sec_name, []):
        if key not in found_keys:
            updated_lines.append(f"{key} = {val}")

    new_sections.append((sec_name, updated_lines))

for sec_name, pairs in desired.items():
    if sec_name not in seen_sections:
        sec_lines = [f"[{sec_name}]"] + [f"{k} = {v}" for k, v in pairs]
        new_sections.append((sec_name, sec_lines))

out = "\n".join("\n".join(sl) for _, sl in new_sections) + "\n"
if out != text:
    tmp = conf_path.with_suffix(".conf.tmp")
    tmp.write_text(out, encoding="utf-8")
    tmp.chmod(0o644)
    tmp.replace(conf_path)
    print("CHANGED=1")
PYEOF
)"
    if printf '%s\n' "$PY_OUT" | grep -q "CHANGED=1"; then
        CHANGED=1
    fi
fi

# 3. Ensure non-root user-space access to Logitech HID++ hidraw devices (must run < 73-seat-late.rules for uaccess ACL)
LEGACY_HIDRAW_RULE="/etc/udev/rules.d/99-logitech-hidraw-uaccess.rules"
HIDRAW_RULE="/etc/udev/rules.d/70-logitech-hidraw-uaccess.rules"
HIDRAW_CONTENT='# Allow active logged-in user (uaccess) to send HID++ 2.0 reports to Logitech BT/Bolt devices without sudo
KERNEL=="hidraw*", KERNELS=="0005:046D:*", MODE="0660", TAG+="uaccess"
KERNEL=="hidraw*", ATTRS{idVendor}=="046d", MODE="0660", TAG+="uaccess"'

REMOVED_LEGACY=0
if [ -f "$LEGACY_HIDRAW_RULE" ]; then
    $SUDO rm -f "$LEGACY_HIDRAW_RULE"
    REMOVED_LEGACY=1
fi

if [ "$REMOVED_LEGACY" -eq 1 ] || [ ! -f "$HIDRAW_RULE" ] || [ "$(cat "$HIDRAW_RULE" 2>/dev/null || true)" != "$HIDRAW_CONTENT" ]; then
    echo "    --> Configuring $HIDRAW_RULE..."
    printf '%s\n' "$HIDRAW_CONTENT" | $SUDO tee "$HIDRAW_RULE" >/dev/null
    $SUDO chmod 644 "$HIDRAW_RULE"
    if command -v udevadm >/dev/null 2>&1; then
        $SUDO udevadm control --reload-rules
        $SUDO udevadm trigger --subsystem-match=hidraw || true
    fi
fi

# 4. Unblock rfkill and ensure bluetooth.service is enabled/running
if command -v rfkill >/dev/null 2>&1; then
    $SUDO rfkill unblock bluetooth || true
fi

if command -v systemctl >/dev/null 2>&1; then
    $SUDO systemctl enable bluetooth.service >/dev/null 2>&1 || true
    if [ "$CHANGED" -eq 1 ] || ! systemctl is-active --quiet bluetooth.service; then
        $SUDO systemctl restart bluetooth.service
    fi
fi

echo "==> [Linux OSConfig] Generic Bluetooth configuration verified."
