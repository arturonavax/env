#!/usr/bin/env bash
set -euo pipefail

. /etc/os-release
if [[ $EUID -ne 0 || ${ID:-} != ubuntu || ! -d /run/systemd/system ]]; then
  echo 'Run this as root on systemd-based Ubuntu.' >&2
  exit 1
fi

directory=/etc/systemd/logind.conf.d
target=$directory/70-anx-lid-lock.conf
install -d -m 0755 "$directory"
temp=$(mktemp "$directory/.anx-lid-lock.XXXXXXXX")
trap 'rm -f -- "$temp"' EXIT
cat > "$temp" <<'EOF'
[Login]
HandleLidSwitch=lock
HandleLidSwitchExternalPower=lock
HandleLidSwitchDocked=lock
EOF
chmod 0644 "$temp"
if ! cmp -s "$temp" "$target"; then
  mv -fT -- "$temp" "$target"
fi

if [[ $(systemctl show -p CanReload --value systemd-logind.service) == yes ]]; then
  systemctl reload systemd-logind.service
else
  # Older Ubuntu versions support SIGHUP, but don't declare reload in the unit.
  systemctl kill --kill-who=main --signal=HUP systemd-logind.service
fi

for _ in {1..20}; do
  active=$(busctl get-property org.freedesktop.login1 /org/freedesktop/login1 \
    org.freedesktop.login1.Manager HandleLidSwitch HandleLidSwitchExternalPower HandleLidSwitchDocked)
  if [[ $active == $'s "lock"\ns "lock"\ns "lock"' ]]; then
    exit 0
  fi
  sleep 0.1
done

echo 'Logind did not load lock for all lid actions. Check systemd-analyze cat-config systemd/logind.conf.' >&2
exit 1
