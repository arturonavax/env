#!/usr/bin/env bash

power() {
    xfconf-query -c xfce4-power-manager -p "/xfce4-power-manager/dpms-on-ac-$1" "${@:2}"
}

apply_display_timers() (
    set -euo pipefail
    # Read both before writing. -n creates an absent property with the correct type.
    keys=$(xfconf-query -c xfce4-power-manager -l)
    previous() {
        if grep -Fxq "/xfce4-power-manager/dpms-on-ac-$1" <<<"$keys"; then
            power "$1"
        fi
    }
    sleep_before=$(previous sleep)
    off_before=$(previous off)
    # Called indirectly by the EXIT trap.
    # shellcheck disable=SC2329
    restore() {
        if [[ -n $2 ]]; then power "$1" -s "$2"; else power "$1" -r; fi
    }
    trap 'restore sleep "$sleep_before" || true; restore off "$off_before" || true' EXIT
    if [[ $sleep_before != 0 ]]; then power sleep -n -t uint -s 0; fi
    if [[ $off_before != 0 ]]; then power off -n -t uint -s 0; fi
    [[ $(power sleep) == 0 && $(power off) == 0 ]]
    trap - EXIT
)

if [[ ${BASH_SOURCE[0]} == "$0" ]]; then
    set -euo pipefail
    . /etc/os-release
    desktop=${XDG_CURRENT_DESKTOP:-${DESKTOP_SESSION:-}}
    if [[ $EUID == 0 || ${ID:-} != ubuntu || ${XDG_SESSION_TYPE:-} != x11 ||
          ! ${desktop,,} =~ (^|:)(xfce|xubuntu)(:|$) ||
          $(< /sys/class/dmi/id/sys_vendor) != Dell* ||
          $(< /sys/class/dmi/id/product_name) != 'XPS 13 9343' ]]; then
        echo 'Run as the desktop user on an Ubuntu Xfce X11 XPS 13 9343.' >&2
        exit 1
    fi

    apply_display_timers
fi
