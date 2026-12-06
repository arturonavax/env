#!/usr/bin/env bash
# ==============================================================================
# Dell XPS 13 9343 (8GB RAM / Ubuntu 26.04+ / Xfce) System & Sandbox Tuning
# ==============================================================================
# Idempotently configures:
#   1. AppArmor profile for Antigravity CLI (agy) to allow unprivileged userns
#      without disabling kernel.apparmor_restrict_unprivileged_userns globally.
#   2. systemd-oomd tuned for 8GB RAM + zram to prevent UI freezes under pressure.
#   3. Sysctl deduplication (removes conflicting vm.swappiness=10 overrides).
#   4. systemd-journald disk/RAM cap for constrained 8GB hosts.
# ==============================================================================
set -euo pipefail

if [ "$(id -u)" -ne 0 ]; then
  echo "Error: run this script with sudo: sudo bash $0" >&2
  exit 1
fi

echo "==> [1/5] Configuring AppArmor profile for Antigravity CLI (agy)..."
cat <<'EOF' > /etc/apparmor.d/antigravity-cli
# AppArmor profile for Antigravity CLI (agy) terminal sandbox (userns)
abi <abi/5.0>,
include <tunables/global>

profile antigravity-cli /home/*/.local/bin/agy flags=(unconfined) {
  userns,
  @{exec_path} mr,

  # Site-specific additions and overrides. See local/README for details.
  include if exists <local/antigravity-cli>
}
EOF
apparmor_parser -r /etc/apparmor.d/antigravity-cli
echo "    AppArmor profile loaded: /etc/apparmor.d/antigravity-cli"

echo "==> [2/5] Configuring systemd-oomd for 8GB RAM + zram..."
mkdir -p /etc/systemd/oomd.conf.d
cat <<'EOF' > /etc/systemd/oomd.conf.d/99-8gb-tuning.conf
[OOM]
SwapUsedLimit=85%
DefaultMemoryPressureLimit=60%
DefaultMemoryPressureDurationSec=20s
EOF
systemctl unmask systemd-oomd.service systemd-oomd.socket 2>/dev/null || true
systemctl daemon-reload
systemctl enable --now systemd-oomd.service
echo "    systemd-oomd active: $(systemctl is-active systemd-oomd.service)"

echo "==> [3/5] Deduplicating sysctl memory overrides..."
if [ -f /etc/sysctl.d/99-xps9343-memory.conf ]; then
  rm -f /etc/sysctl.d/99-dev-opt.conf /etc/sysctl.d/99-performance.conf
fi
cat <<'EOF' > /etc/sysctl.d/99-xps9343-memory.conf
# Prioritize zram compression in RAM over dropping executable page cache
vm.swappiness = 180
vm.page-cluster = 0

# Prevent X11 UI stalls from synchronous reclaim on 4-thread Broadwell i7-5500U
vm.watermark_boost_factor = 0
vm.watermark_scale_factor = 125
vm.min_free_kbytes = 65536

# Reduce blocking dirty writebacks on SATA M.2 SSD
vm.dirty_ratio = 15
vm.dirty_background_ratio = 5
vm.vfs_cache_pressure = 50
EOF
sysctl --system >/dev/null
echo "    Active vm.swappiness=$(sysctl -n vm.swappiness), vm.vfs_cache_pressure=$(sysctl -n vm.vfs_cache_pressure)"

echo "==> [4/5] Capping systemd-journald memory and disk usage..."
mkdir -p /etc/systemd/journald.conf.d
cat <<'EOF' > /etc/systemd/journald.conf.d/99-8gb-limit.conf
[Journal]
SystemMaxUse=200M
RuntimeMaxUse=64M
EOF
systemctl restart systemd-journald.service


echo "==> [5/5] Configuring X11 libinput touchpad scroll (macOS parity: NaturalScrolling=false)..."
mkdir -p /etc/X11/xorg.conf.d
cat <<'EOF' > /etc/X11/xorg.conf.d/40-libinput.conf
Section "InputClass"
    Identifier "libinput touchpad catchall"
    MatchIsTouchpad "on"
    MatchDevicePath "/dev/input/event*"
    Driver "libinput"
    Option "Tapping" "on"
    Option "NaturalScrolling" "false"
    Option "ScrollMethod" "twofinger"
    Option "HorizontalScrolling" "true"
    Option "ScrollPixelDistance" "28"
    Option "AccelSpeed" "0.25"
    Option "ClickMethod" "buttonareas"
    Option "DisableWhileTyping" "true"
EndSection
EOF
echo "    Written /etc/X11/xorg.conf.d/40-libinput.conf (NaturalScrolling=false)"

echo "==> Done. Restart 'agy' and run '/config' -> 'auto' (or 'agy --mode=auto') to use the sandbox."
