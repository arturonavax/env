#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
. manifests/hacks/xps9343-xfce-display/apply.sh

state=$(mktemp -d)
trap 'rm -rf -- "$state"' EXIT
printf '20\n' > "$state/sleep"
printf '30\n' > "$state/off"
xfconf-query() {
    [[ $1 == -c && $2 == xfce4-power-manager ]] || exit 2
    if [[ $3 == -l ]]; then
        printf '/xfce4-power-manager/dpms-on-ac-%s\n' sleep off
        return
    fi
    local key=${4##*-}
    [[ $4 == "/xfce4-power-manager/dpms-on-ac-$key" && ( $key == off || $key == sleep ) ]] || exit 3
    if [[ $# == 4 ]]; then cat "$state/$key"; return; fi
    if [[ $key == off && ${!#} == 0 && ${fail_off:-} == 1 ]]; then return 23; fi
    echo "${!#}" > "$state/$key"
    echo "$key" >> "$state/writes"
}

# Run outside a conditional so Bash retains errexit inside the subshell.
set +e
fail_off=1 apply_display_timers
status=$?
set -e
[[ $status == 23 && $(< "$state/sleep") == 20 && $(< "$state/off") == 30 ]]
apply_display_timers
[[ $(< "$state/sleep") == 0 && $(< "$state/off") == 0 ]]
: > "$state/writes"
apply_display_timers
[[ ! -s $state/writes ]]
