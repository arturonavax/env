#!/usr/bin/env bash
set -euo pipefail

. /etc/os-release
desktop=${XDG_CURRENT_DESKTOP:-${DESKTOP_SESSION:-}}
if [[ ${ID:-} != ubuntu || ! ${desktop,,} =~ (^|:)(xfce|xubuntu)(:|$) || ! -d /run/systemd/system ]]; then
  echo 'Run this in a systemd-based Ubuntu Xfce session.' >&2
  exit 1
fi

logind_property() {
  busctl get-property org.freedesktop.login1 /org/freedesktop/login1 \
    org.freedesktop.login1.Manager "$1"
}

# Change the lid handler only while the lid is open.
lid_closed=$(logind_property LidClosed)
if [[ $lid_closed != 'b false' ]]; then
  echo 'Open the lid before applying this setting.' >&2
  exit 1
fi

channel=xfce4-power-manager
for source in ac battery; do
  # Xfce's LID_TRIGGER_LOCK_SCREEN enum value.
  xfconf-query -c "$channel" -p "/xfce4-power-manager/lid-action-on-$source" \
    -n -t uint -s 3
done

use_logind=false
if [[ $(logind_property HandleLidSwitch) == 's "lock"' &&
      $(logind_property HandleLidSwitchExternalPower) == 's "lock"' &&
      $(logind_property HandleLidSwitchDocked) == 's "lock"' ]]; then
  use_logind=true
fi
xfconf-query -c "$channel" -p /xfce4-power-manager/logind-handle-lid-switch \
  -n -t bool -s "$use_logind"
