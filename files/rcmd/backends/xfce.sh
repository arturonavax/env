#!/usr/bin/env bash
# ==============================================================================
# rcmd backend: XFCE (xfwm4 / EWMH via xdotool & wmctrl)
# Native window focus and cycling for XFCE4 desktops
# ==============================================================================

_xfce_dir="${BASH_SOURCE[0]%/*}"
[[ "$_xfce_dir" == "${BASH_SOURCE[0]}" ]] && _xfce_dir="."

# Ensure x11 base backend is loaded for EWMH primitives
if ! declare -f rcmd_backend_x11 >/dev/null 2>&1; then
    if [ -f "$_xfce_dir/x11.sh" ]; then
        # shellcheck source=/dev/null
        source "$_xfce_dir/x11.sh"
    elif [ -f "$HOME/.local/lib/rcmd/backends/x11.sh" ]; then
        # shellcheck source=/dev/null
        source "$HOME/.local/lib/rcmd/backends/x11.sh"
    fi
fi

rcmd_backend_xfce() {
    local key="${1,,}"
    local cmd="$2"
    local pattern="${3:-$cmd}"
    local match_mode="${4:-class}"

    # Delegate to x11 backend with xfwm4-specific adjustments
    if declare -f rcmd_backend_x11 >/dev/null 2>&1; then
        rcmd_backend_x11 "$key" "$cmd" "$pattern" "$match_mode"
        return $?
    fi

    # Fallback to direct launch if x11 backend is unavailable
    if [ -n "$cmd" ]; then
        if declare -f rcmd_launch >/dev/null 2>&1; then
            rcmd_launch "$cmd"
        else
            flock -u 9 2>/dev/null || true
            exec 9>&- 2>/dev/null || true
            nohup bash -c "$cmd" </dev/null >/dev/null 2>&1 &
        fi
    fi
}
