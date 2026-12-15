#!/usr/bin/env bash
# ==============================================================================
# Dell XPS 13 9343 Broadcom BCM20702A1 (0a5c:216f) Hardware Firmware & Power Hack
# ==============================================================================
# Resolves hardware-specific issues for Broadcom BCM20702A1 [0a5c:216f]:
#   1. Missing Broadcom firmware patch (/lib/firmware/brcm/BCM20702A1-0a5c-216f.hcd),
#      which leaves the controller on unpatched ROM build 0000 and breaks BLE/HID/A2DP.
#   2. USB autosuspend causing dropouts on HID peripherals (Keychron K3, MX Master 3S).
# Generic BlueZ/PipeWire settings live in scripts/osconfig/linux-bluetooth.sh.
# ==============================================================================

set -euo pipefail

if [ "$(id -u)" -eq 0 ]; then
    SUDO=""
else
    SUDO="sudo"
fi

FW_DIR="/lib/firmware/brcm"
FW_FILE="${FW_DIR}/BCM20702A1-0a5c-216f.hcd"
FW_URL="https://raw.githubusercontent.com/winterheart/broadcom-bt-firmware/master/brcm/BCM20702A1-0a5c-216f.hcd"
FW_MD5="356ecc4d52b344109b55b3c96d6ec4d0"

echo "==> [Dell XPS 13 9343] Verifying Broadcom BCM20702A1 hardware firmware..."

# 1. Hardware guard
if ! lsusb -d 0a5c:216f >/dev/null 2>&1; then
    echo "    ℹ No Broadcom BCM20702A1 (0a5c:216f) USB adapter detected. Skipping."
    exit 0
fi

# 2. Install verified Broadcom BCM20702A1 firmware patch
FIRMWARE_UPDATED=0
CURRENT_MD5=""
if [ -f "$FW_FILE" ]; then
    CURRENT_MD5="$(md5sum "$FW_FILE" | awk '{print $1}')"
fi

if [ "$CURRENT_MD5" != "$FW_MD5" ]; then
    echo "    --> Downloading BCM20702A1-0a5c-216f.hcd firmware patch..."
    TMP_FW="$(mktemp)"
    trap 'rm -f "$TMP_FW"' EXIT

    if command -v curl >/dev/null 2>&1; then
        curl -fsSL "$FW_URL" -o "$TMP_FW"
    elif command -v wget >/dev/null 2>&1; then
        wget -qO "$TMP_FW" "$FW_URL"
    else
        echo "Error: neither curl nor wget is available to download firmware." >&2
        exit 1
    fi

    ACTUAL_MD5="$(md5sum "$TMP_FW" | awk '{print $1}')"
    if [ "$ACTUAL_MD5" != "$FW_MD5" ]; then
        echo "Error: firmware MD5 mismatch (expected $FW_MD5, got $ACTUAL_MD5)." >&2
        exit 1
    fi

    $SUDO install -d -m 755 "$FW_DIR"
    $SUDO install -m 644 "$TMP_FW" "${FW_FILE}.tmp"
    $SUDO mv -f "${FW_FILE}.tmp" "$FW_FILE"
    rm -f "$TMP_FW"
    trap - EXIT
    FIRMWARE_UPDATED=1
    echo "    ✓ Installed verified firmware: $FW_FILE (md5: $FW_MD5)"
else
    echo "    ✓ Firmware already present and verified: $FW_FILE"
fi

# 3. Configure btusb module options (disable USB autosuspend + HCI reset on init)
MODPROBE_FILE="/etc/modprobe.d/btusb-bcm20702.conf"
MODPROBE_CONTENT="# Dell XPS 13 9343 (BCM20702A1 0a5c:216f): disable USB autosuspend for HID stability and reset HCI on init
options btusb enable_autosuspend=0 reset=1"

if [ ! -f "$MODPROBE_FILE" ] || [ "$(cat "$MODPROBE_FILE" 2>/dev/null || true)" != "$MODPROBE_CONTENT" ]; then
    echo "    --> Configuring $MODPROBE_FILE..."
    printf '%s\n' "$MODPROBE_CONTENT" | $SUDO tee "$MODPROBE_FILE" >/dev/null
    $SUDO chmod 644 "$MODPROBE_FILE"
fi

# 4. Configure udev rule to keep Broadcom USB controller power/control=on
UDEV_FILE="/etc/udev/rules.d/50-bcm20702-bt-power.rules"
UDEV_CONTENT='# Keep Broadcom BCM20702A1 Bluetooth USB controller awake to prevent HID mouse/keyboard dropouts
ACTION=="add", SUBSYSTEM=="usb", ATTR{idVendor}=="0a5c", ATTR{idProduct}=="216f", TEST=="power/control", ATTR{power/control}="on"'

if [ ! -f "$UDEV_FILE" ] || [ "$(cat "$UDEV_FILE" 2>/dev/null || true)" != "$UDEV_CONTENT" ]; then
    echo "    --> Configuring $UDEV_FILE..."
    printf '%s\n' "$UDEV_CONTENT" | $SUDO tee "$UDEV_FILE" >/dev/null
    $SUDO chmod 644 "$UDEV_FILE"
    $SUDO udevadm control --reload-rules
    $SUDO udevadm trigger --subsystem-match=usb --attr-match=idVendor=0a5c --attr-match=idProduct=216f || true
fi

# 5. Unblock rfkill, reload btusb so firmware patch is loaded, and restart bluetooth
if command -v rfkill >/dev/null 2>&1; then
    $SUDO rfkill unblock bluetooth || true
fi

if [ "$FIRMWARE_UPDATED" = "1" ] || lsmod | grep -q "^btusb "; then
    echo "    --> Reloading btusb kernel module..."
    $SUDO systemctl stop bluetooth.service || true
    if $SUDO modprobe -r btusb 2>/dev/null; then
        $SUDO modprobe btusb enable_autosuspend=0 reset=1
    else
        echo "    ⚠ Could not unload btusb while in use; a reboot may be required to load the new firmware."
    fi
fi

$SUDO systemctl enable bluetooth.service >/dev/null 2>&1 || true
$SUDO systemctl restart bluetooth.service
sleep 2

echo "    ✓ Adapter status:"
timeout 5 bluetoothctl -- show </dev/null | grep -E "Controller|Name:|Powered:|Pairable:|Discovering:" || true
echo "    ✓ Recent BCM20702A1 kernel log:"
journalctl -b -k --no-pager 2>/dev/null | grep -i -E "BCM20702A1|firmware|hci0" | tail -n 6 || true

echo "==> [Dell XPS 13 9343] Broadcom BCM20702A1 hardware hack applied."
