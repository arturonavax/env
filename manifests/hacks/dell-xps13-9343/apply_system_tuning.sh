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
#   5. X11 libinput touchpad scroll (macOS parity: NaturalScrolling=false).
#   6. thermald activation and post-resume CPU governor fix (schedutil + EPB=6).
#   7. Reclaim 512 MiB RAM from unused crashkernel= reservation when USE_KDUMP=0.
#   8. Remove obsolete/tainting /etc/modprobe.d/i915-xps9343.conf override.
# ==============================================================================
set -euo pipefail

if [ "$(id -u)" -ne 0 ]; then
  echo "Error: run this script with sudo: sudo bash $0" >&2
  exit 1
fi

echo "==> [1/8] Configuring AppArmor profile for Antigravity CLI (agy)..."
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

echo "==> [2/8] Configuring systemd-oomd for 8GB RAM + zram..."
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

echo "==> [3/8] Deduplicating sysctl memory overrides..."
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

echo "==> [4/8] Capping systemd-journald memory and disk usage..."
mkdir -p /etc/systemd/journald.conf.d
cat <<'EOF' > /etc/systemd/journald.conf.d/99-8gb-limit.conf
[Journal]
SystemMaxUse=200M
RuntimeMaxUse=64M
EOF
systemctl restart systemd-journald.service


echo "==> [5/8] Configuring X11 libinput touchpad scroll (macOS parity: NaturalScrolling=false)..."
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
    Option "ScrollPixelDistance" "12"
    Option "AccelSpeed" "0.0"
    Option "ClickMethod" "buttonareas"
    Option "DisableWhileTyping" "true"
EndSection
EOF
echo "    Written /etc/X11/xorg.conf.d/40-libinput.conf (NaturalScrolling=false)"

echo "==> [6/8] Enabling thermald and fixing post-resume CPU governor..."
if systemctl list-unit-files thermald.service 2>/dev/null | grep -q "^thermald\.service"; then
  systemctl unmask thermald.service 2>/dev/null || true
  systemctl enable --now thermald.service
  echo "    thermald active: $(systemctl is-active thermald.service)"
else
  echo "    thermald.service not installed; skipping."
fi

if [ -f /etc/systemd/system-sleep/99-performance-resume.sh ]; then
  sed -i 's/echo performance > \$g/echo schedutil > \$g/g; s/echo 0 > \$p/echo 6 > \$p/g' /etc/systemd/system-sleep/99-performance-resume.sh
  echo "    Updated /etc/systemd/system-sleep/99-performance-resume.sh (schedutil + EPB=6)"
fi

for g in /sys/devices/system/cpu/cpu*/cpufreq/scaling_governor; do
  [ -f "$g" ] && [ "$(cat "$g" 2>/dev/null)" = "performance" ] && echo schedutil > "$g" 2>/dev/null || true
done
for p in /sys/devices/system/cpu/cpu*/power/energy_perf_bias; do
  [ -f "$p" ] && [ "$(cat "$p" 2>/dev/null)" = "0" ] && echo 6 > "$p" 2>/dev/null || true
done

echo "==> [7/8] Reclaiming 512 MiB RAM from unused crashkernel= reservation..."
USE_KDUMP_VAL="$(awk -F= '/^USE_KDUMP=/{print $2; exit}' /etc/default/kdump-tools 2>/dev/null || true)"
if [ -f /etc/default/grub.d/kdump-tools.cfg ] && [ "$USE_KDUMP_VAL" != "1" ]; then
  GRUB_DROPIN="/etc/default/grub.d/zz-xps9343-no-crashkernel.cfg"
  GRUB_DROPIN_CONTENT='# Dell XPS 13 9343 (8GB RAM): reclaim 512M crashkernel reservation when USE_KDUMP=0
GRUB_CMDLINE_LINUX_DEFAULT="$(printf "%s" "$GRUB_CMDLINE_LINUX_DEFAULT" | sed -E "s/(^| )crashkernel=[^ ]+//g; s/^ //")"'
  GRUB_CURRENT="$(cat "$GRUB_DROPIN" 2>/dev/null || true)"
  GRUB_CHANGED=0
  if [ ! -f "$GRUB_DROPIN" ] || [ "$GRUB_CURRENT" != "$GRUB_DROPIN_CONTENT" ]; then
    printf '%s\n' "$GRUB_DROPIN_CONTENT" > "$GRUB_DROPIN"
    chmod 644 "$GRUB_DROPIN"
    echo "    Written $GRUB_DROPIN"
    GRUB_CHANGED=1
  fi
  if [ "$GRUB_CHANGED" = "1" ] || ( [ -f /boot/grub/grub.cfg ] && grep -q "crashkernel=" /boot/grub/grub.cfg ); then
    update-grub
    echo "    Updated GRUB config (crashkernel= removed; takes effect on next reboot)."
  else
    echo "    GRUB config already free of crashkernel=."
  fi
else
  echo "    kdump enabled or drop-in not present; skipping."
fi

echo "==> [8/8] Removing obsolete/tainting /etc/modprobe.d/i915-xps9343.conf..."
if [ -f /etc/modprobe.d/i915-xps9343.conf ]; then
  rm -f /etc/modprobe.d/i915-xps9343.conf
  update-initramfs -u
  echo "    Removed /etc/modprobe.d/i915-xps9343.conf and rebuilt initramfs (takes effect on next reboot)."
else
  echo "    /etc/modprobe.d/i915-xps9343.conf already absent."
fi

echo "==> Done. Restart 'agy' and run '/config' -> 'auto' (or 'agy --mode=auto') to use the sandbox."
