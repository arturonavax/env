#!/usr/bin/env bash
# ==============================================================================
# Dell XPS 13 9343 Broadcom BCM4352 (Dell Wireless 1560) Driver & Mesh Optimization
# ==============================================================================
# Resolves:
#   1. Missing kernel module 'wl' after system updates or package purges.
#   2. Conflicting 'bcma' driver preventing 802.11ac hardware initialization.
#   3. Broadcom 'wl' MPC power-saving and PCIe runtime PM stalls.
#   4. NetworkManager default powersave (3) and scan MAC randomization issues.
#   5. Sticky-client dropouts on Wi-Fi Mesh networks caused by 'wl' lacking
#      nl80211 CQM signal monitoring (wpa_supplicant bgscan failure).
# ==============================================================================

set -euo pipefail

if [ "$(id -u)" -eq 0 ]; then
    SUDO=""
else
    SUDO="sudo"
fi

# Writes content to a privileged target path only when it differs from disk.
# Prints "changed" or "unchanged" on stdout.
sync_privileged_file() {
    local target="$1"
    local mode="$2"
    local content="$3"
    local current=""

    if [ -f "$target" ]; then
        current="$(cat "$target" 2>/dev/null || true)"
    fi

    if [ ! -f "$target" ] || [ "$current" != "$content" ]; then
        $SUDO install -d -m 755 "$(dirname "$target")"
        printf '%s\n' "$content" | $SUDO tee "$target" >/dev/null
        $SUDO chmod "$mode" "$target"
        echo "changed"
    else
        echo "unchanged"
    fi
}

echo "==> [Dell XPS 13 9343] Verifying Broadcom BCM4352 Wi-Fi Driver & Mesh Tuning..."

# 0. Unmask packagekit if masked to prevent D-Bus GDBus noise
$SUDO systemctl unmask packagekit.service 2>/dev/null || true

# 1. Check if Broadcom 4352 PCI hardware is present
if ! lspci -d 14e4:43b1 >/dev/null 2>&1 && ! lspci 2>/dev/null | grep -qi "BCM4352"; then
    echo "    ℹ No Broadcom BCM4352 hardware detected on PCI bus. Skipping."
    exit 0
fi

# 2. Check and install broadcom-sta-dkms
if ! dpkg -s broadcom-sta-dkms >/dev/null 2>&1 || ! dpkg -s broadcom-sta-dkms 2>/dev/null | grep -q "Status: install ok installed"; then
    echo "    --> Installing broadcom-sta-dkms..."
    $SUDO apt-get install -y broadcom-sta-dkms
fi

# 3. Ensure conflicting 'bcma' kernel driver is unloaded
if lsmod | grep -q "^bcma "; then
    echo "    --> Unloading conflicting 'bcma' module..."
    $SUDO modprobe -r bcma 2>/dev/null || true
fi

# 4. Configure Broadcom 'wl' modprobe options (disable Minimum Power Consumption)
MODPROBE_FILE="/etc/modprobe.d/wl-bcm4352.conf"
MODPROBE_CONTENT="# Dell XPS 13 9343 (BCM4352 14e4:43b1): disable Minimum Power Consumption (MPC)
# for link stability and responsive mesh roaming
options wl nompc=1"

MODPROBE_UPDATED=0
if [ "$(sync_privileged_file "$MODPROBE_FILE" 644 "$MODPROBE_CONTENT")" = "changed" ]; then
    echo "    ✓ Configured $MODPROBE_FILE (nompc=1)"
    MODPROBE_UPDATED=1
fi

# 5. Configure udev rule to keep Broadcom BCM4352 PCIe device awake
UDEV_FILE="/etc/udev/rules.d/50-bcm4352-wifi-power.rules"
UDEV_CONTENT='# Keep Broadcom BCM4352 Wi-Fi PCIe adapter awake to prevent roaming stalls and dropouts
ACTION=="add", SUBSYSTEM=="pci", ATTR{vendor}=="0x14e4", ATTR{device}=="0x43b1", TEST=="power/control", ATTR{power/control}="on"'

if [ "$(sync_privileged_file "$UDEV_FILE" 644 "$UDEV_CONTENT")" = "changed" ]; then
    echo "    ✓ Configured $UDEV_FILE"
    $SUDO udevadm control --reload-rules
    $SUDO udevadm trigger --subsystem-match=pci --attr-match=vendor=0x14e4 --attr-match=device=0x43b1 || true
fi

# 6. Configure NetworkManager mesh & stability drop-in
NM_CONF_FILE="/etc/NetworkManager/conf.d/99-bcm4352-wifi-mesh.conf"
NM_CONF_CONTENT="[connection]
# Disable Wi-Fi powersave (2 = disable), overriding default-wifi-powersave-on.conf (3)
wifi.powersave = 2

[device]
# Disable MAC randomization during scans (Broadcom wl roaming breaks with randomized scan MACs)
wifi.scan-rand-mac-address = no"

NM_UPDATED=0
if [ "$(sync_privileged_file "$NM_CONF_FILE" 644 "$NM_CONF_CONTENT")" = "changed" ]; then
    echo "    ✓ Configured $NM_CONF_FILE"
    NM_UPDATED=1
fi

# 7. Load or reload the proprietary 'wl' module with nompc=1
MODULE_LOADED_FRESH=0
NOMPC_PARAM="/sys/module/wl/parameters/nompc"
CURRENT_NOMPC="$(cat "$NOMPC_PARAM" 2>/dev/null || true)"
if ! lsmod | grep -q "^wl "; then
    echo "    --> Loading Broadcom 'wl' kernel module (nompc=1)..."
    $SUDO modprobe wl nompc=1
    MODULE_LOADED_FRESH=1
elif [ "$MODPROBE_UPDATED" = "1" ] || ( [ -r "$NOMPC_PARAM" ] && [ "$CURRENT_NOMPC" != "1" ] ); then
    echo "    --> Reloading Broadcom 'wl' kernel module to apply nompc=1..."
    if $SUDO modprobe -r wl 2>/dev/null; then
        $SUDO modprobe wl nompc=1
        NM_UPDATED=1
    else
        echo "    ⚠ Could not unload 'wl' while in use; a reboot will apply nompc=1."
    fi
fi

# 8. Install Mesh Roaming Watchdog (compensates for wl lacking nl80211 CQM)
ROAM_SCRIPT="/usr/local/sbin/bcm4352-mesh-roam"
read -r -d '' ROAM_SCRIPT_CONTENT << 'EOF' || true
#!/usr/bin/env bash
# Mesh Wi-Fi roaming watchdog for Broadcom BCM4352 (wl), which lacks nl80211 CQM
# signal monitoring and causes wpa_supplicant bgscan to fall back to 300s intervals.

set -u

POLL_INTERVAL=10
FALLBACK_SCAN_INTERVAL=120
BACKOFF_SCAN_INTERVAL=300
MAX_EMPTY_RSSI_SCANS=2
ROAM_THRESHOLD_DBM=-67
MIN_CANDIDATE_DBM=-75
HYSTERESIS_DBM=12
BAND_5GHZ_BONUS=4
COOLDOWN_SEC=30

LAST_ROAM_TS=0
LAST_FALLBACK_SCAN_TS=0
EMPTY_RSSI_SCANS=0

run_wpa_cli() {
    if command -v timeout >/dev/null 2>&1; then
        timeout 5 wpa_cli "$@"
    else
        wpa_cli "$@"
    fi
}

find_wl_iface() {
    local drv_link
    for drv_link in /sys/class/net/*/device/driver; do
        [ -e "$drv_link" ] || continue
        if [ "$(basename "$(readlink -f "$drv_link")")" = "wl" ]; then
            basename "$(dirname "$(dirname "$drv_link")")"
            return 0
        fi
    done
    return 1
}

get_current_rssi() {
    local iface="$1"
    local rssi=""
    local signal=""

    rssi="$(run_wpa_cli -i "$iface" signal_poll 2>/dev/null | awk -F= '/^RSSI=/{print $2; exit}' || true)"
    if [[ "$rssi" =~ ^-[0-9]+$ ]] && [ "$rssi" -ge -100 ] && [ "$rssi" -le -10 ]; then
        echo "$rssi"
        return 0
    fi

    # Fallback when wl does not expose signal_poll: read NetworkManager cached percentage
    if command -v nmcli >/dev/null 2>&1; then
        signal="$(nmcli -t -f IN-USE,SIGNAL dev wifi list ifname "$iface" --rescan no 2>/dev/null | awk -F: '$1=="*"{print $2; exit}' || true)"
        if [[ "$signal" =~ ^[0-9]+$ ]] && [ "$signal" -gt 0 ]; then
            echo $(( (signal / 2) - 100 ))
            return 0
        fi
    fi

    return 1
}

while true; do
    IFACE="$(find_wl_iface || true)"
    if [ -z "$IFACE" ]; then
        sleep "$POLL_INTERVAL"
        continue
    fi

    STATUS="$(run_wpa_cli -i "$IFACE" status 2>/dev/null || true)"
    WPA_STATE="$(printf '%s\n' "$STATUS" | awk -F= '/^wpa_state=/{print $2; exit}')"
    CUR_SSID="$(printf '%s\n' "$STATUS" | awk -F= '/^ssid=/{sub(/^ssid=/,""); print; exit}')"
    CUR_BSSID="$(printf '%s\n' "$STATUS" | awk -F= '/^bssid=/{print tolower($2); exit}')"
    CUR_FREQ="$(printf '%s\n' "$STATUS" | awk -F= '/^freq=/{print $2; exit}')"

    if [ "$WPA_STATE" != "COMPLETED" ] || [ -z "$CUR_SSID" ] || [ -z "$CUR_BSSID" ]; then
        sleep "$POLL_INTERVAL"
        continue
    fi

    NOW="$(date +%s)"
    CUR_RSSI="$(get_current_rssi "$IFACE" || true)"

    if [ -z "$CUR_RSSI" ]; then
        if [ "$EMPTY_RSSI_SCANS" -lt "$MAX_EMPTY_RSSI_SCANS" ]; then
            SCAN_INTERVAL="$FALLBACK_SCAN_INTERVAL"
        else
            SCAN_INTERVAL="$BACKOFF_SCAN_INTERVAL"
        fi
        if [ $((NOW - LAST_FALLBACK_SCAN_TS)) -ge "$SCAN_INTERVAL" ]; then
            run_wpa_cli -i "$IFACE" scan >/dev/null 2>&1 || true
            LAST_FALLBACK_SCAN_TS="$NOW"
            EMPTY_RSSI_SCANS=$((EMPTY_RSSI_SCANS + 1))
        fi
        sleep "$POLL_INTERVAL"
        continue
    fi

    EMPTY_RSSI_SCANS=0

    if [ "$CUR_RSSI" -lt "$ROAM_THRESHOLD_DBM" ] && [ $((NOW - LAST_ROAM_TS)) -ge "$COOLDOWN_SEC" ]; then
        run_wpa_cli -i "$IFACE" scan >/dev/null 2>&1 || true
        sleep 3
        LAST_FALLBACK_SCAN_TS="$(date +%s)"

        CUR_FREQ="${CUR_FREQ:-0}"
        if [ "$CUR_FREQ" -ge 5000 ] 2>/dev/null; then
            CUR_SCORE=$((CUR_RSSI + BAND_5GHZ_BONUS))
        else
            CUR_SCORE="$CUR_RSSI"
        fi

        BEST_CANDIDATE="$(run_wpa_cli -i "$IFACE" scan_results 2>/dev/null | awk -F'\t' \
            -v cur_ssid="$CUR_SSID" \
            -v cur_bssid="$CUR_BSSID" \
            -v cur_score="$CUR_SCORE" \
            -v min_rssi="$MIN_CANDIDATE_DBM" \
            -v hyst="$HYSTERESIS_DBM" \
            -v bonus="$BAND_5GHZ_BONUS" '
            NR == 1 { next }
            NF >= 5 {
                bssid = tolower($1)
                freq = $2 + 0
                rssi = $3 + 0
                ssid = $5
                for (i = 6; i <= NF; i++) ssid = ssid "\t" $i
                if (ssid == cur_ssid && bssid != cur_bssid && rssi > min_rssi) {
                    score = rssi + (freq >= 5000 ? bonus : 0)
                    if ((score - cur_score) >= hyst && (!found || score > best_score)) {
                        found = 1
                        best_score = score
                        best_bssid = bssid
                        best_rssi = rssi
                        best_freq = freq
                    }
                }
            }
            END {
                if (found) printf "%s %d %d\n", best_bssid, best_rssi, best_freq
            }' || true)"

        if [ -n "$BEST_CANDIDATE" ]; then
            BEST_BSSID="$(printf '%s' "$BEST_CANDIDATE" | awk '{print $1}')"
            BEST_RSSI="$(printf '%s' "$BEST_CANDIDATE" | awk '{print $2}')"
            BEST_FREQ="$(printf '%s' "$BEST_CANDIDATE" | awk '{print $3}')"

            ROAM_OUT="$(run_wpa_cli -i "$IFACE" roam "$BEST_BSSID" 2>/dev/null || true)"
            if [ "$ROAM_OUT" = "OK" ]; then
                logger -t bcm4352-mesh-roam "Roamed $IFACE from $CUR_BSSID (${CUR_RSSI} dBm) to $BEST_BSSID (${BEST_RSSI} dBm, ${BEST_FREQ} MHz)"
                LAST_ROAM_TS="$(date +%s)"
            else
                logger -t bcm4352-mesh-roam "Roam to $BEST_BSSID failed ($ROAM_OUT) at ${CUR_RSSI} dBm"
                if [ "$CUR_RSSI" -le -78 ]; then
                    run_wpa_cli -i "$IFACE" reassociate >/dev/null 2>&1 || true
                    LAST_ROAM_TS="$(date +%s)"
                fi
            fi
        fi
    fi

    sleep "$POLL_INTERVAL"
done
EOF

ROAM_UNIT="/etc/systemd/system/bcm4352-mesh-roam.service"
ROAM_UNIT_CONTENT="[Unit]
Description=Broadcom BCM4352 (wl) Mesh Wi-Fi Roaming Watchdog
After=NetworkManager.service wpa_supplicant.service
Wants=NetworkManager.service wpa_supplicant.service

[Service]
Type=simple
ExecStart=/usr/local/sbin/bcm4352-mesh-roam
Restart=always
RestartSec=5

[Install]
WantedBy=multi-user.target"

ROAM_UPDATED=0
if [ "$(sync_privileged_file "$ROAM_SCRIPT" 755 "$ROAM_SCRIPT_CONTENT")" = "changed" ]; then
    echo "    ✓ Installed $ROAM_SCRIPT"
    ROAM_UPDATED=1
fi
if [ "$(sync_privileged_file "$ROAM_UNIT" 644 "$ROAM_UNIT_CONTENT")" = "changed" ]; then
    echo "    ✓ Installed $ROAM_UNIT"
    ROAM_UPDATED=1
fi

if [ "$ROAM_UPDATED" = "1" ]; then
    $SUDO systemctl daemon-reload
    $SUDO systemctl enable --now bcm4352-mesh-roam.service
    $SUDO systemctl restart bcm4352-mesh-roam.service
elif ! systemctl is-active --quiet bcm4352-mesh-roam.service 2>/dev/null; then
    $SUDO systemctl enable --now bcm4352-mesh-roam.service
fi

# 8b. Install S3 suspend/resume hook to cleanly reload Broadcom 'wl' across sleep
SLEEP_HOOK="/etc/systemd/system-sleep/50-bcm4352-wl-resume.sh"
read -r -d '' SLEEP_HOOK_CONTENT << 'EOF' || true
#!/bin/sh
# Cleanly pause watchdog and unload/reload Broadcom 'wl' across S3 suspend
# to prevent post-resume ERROR @wl_notify_scan_status and silent link/kernel stalls.
case "$1" in
    pre)
        systemctl stop bcm4352-mesh-roam.service 2>/dev/null || true
        modprobe -r wl 2>/dev/null || true
        ;;
    post)
        modprobe wl 2>/dev/null || true
        sleep 2
        systemctl start bcm4352-mesh-roam.service 2>/dev/null || true
        ;;
esac
EOF

if [ "$(sync_privileged_file "$SLEEP_HOOK" 755 "$SLEEP_HOOK_CONTENT")" = "changed" ]; then
    echo "    ✓ Installed $SLEEP_HOOK"
fi

# 9. Restart NetworkManager only if newly loaded, config changed, or wireless interface is missing
if [ "$MODULE_LOADED_FRESH" = "1" ] || [ "$NM_UPDATED" = "1" ] || ! (command -v nmcli >/dev/null 2>&1 && nmcli dev 2>/dev/null | grep -qE "wifi|wlan"); then
    echo "    --> Refreshing NetworkManager service to apply Wi-Fi mesh settings..."
    $SUDO systemctl restart NetworkManager
    for _ in $(seq 1 10); do
        if nmcli dev 2>/dev/null | grep -qE "wifi|wlan"; then
            break
        fi
        sleep 1
    done
fi

# 10. Verify wireless device detection
if command -v nmcli >/dev/null 2>&1; then
    echo "    ✓ Wireless device status:"
    nmcli dev | grep -E "wifi|wlan" || echo "    ℹ Wi-Fi interface is initializing..."
fi

echo "==> [Dell XPS 13 9343] Broadcom Wi-Fi driver & mesh roaming suite verified and active."