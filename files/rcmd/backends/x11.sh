#!/usr/bin/env bash
# ==============================================================================
# rcmd backend: X11 (Native C X11/EWMH engine + zero-dep Python ctypes fallback)
# Supports:
# - Non-focusing sister window restacking (preserves Alt-Tab MRU order)
# - Stable multi-window cycling, dynamic letter matching, title/class mode
# - Single-round-trip X11 property queries and detached app launching
# ==============================================================================

_x11_dir="${BASH_SOURCE[0]%/*}"
[[ "$_x11_dir" == "${BASH_SOURCE[0]}" ]] && _x11_dir="."

rcmd_x11_cache_bin() {
    echo "${XDG_CACHE_HOME:-$HOME/.cache}/rcmd/rcmd-x11"
}

rcmd_x11_find_asset() {
    local name="$1"
    if [ -f "$_x11_dir/$name" ]; then
        echo "$_x11_dir/$name"
        return 0
    fi
    if [ -f "$HOME/.local/lib/rcmd/backends/$name" ]; then
        echo "$HOME/.local/lib/rcmd/backends/$name"
        return 0
    fi
    return 1
}

rcmd_x11_python() {
    if [ -x "/usr/bin/python3" ]; then
        echo "/usr/bin/python3"
        return 0
    fi
    command -v python3 2>/dev/null
}

rcmd_x11_build() {
    local force="${1:-0}"
    local src cache_bin cache_dir tmp_bin cc_bin=""
    src="$(rcmd_x11_find_asset "x11_engine.c")" || return 1
    cache_bin="$(rcmd_x11_cache_bin)"

    if [ "$force" -eq 0 ] && [ -x "$cache_bin" ] && [ "$cache_bin" -nt "$src" ]; then
        return 0
    fi

    for candidate in cc gcc clang; do
        if command -v "$candidate" >/dev/null 2>&1; then
            cc_bin="$candidate"
            break
        fi
    done
    [ -z "$cc_bin" ] && return 1

    cache_dir="${cache_bin%/*}"
    mkdir -p "$cache_dir" 2>/dev/null || return 1
    tmp_bin="${cache_bin}.tmp.$$"

    if "$cc_bin" -std=c11 -O2 -Wall -Wextra "$src" -ldl -o "$tmp_bin" >/dev/null 2>&1; then
        chmod 755 "$tmp_bin" 2>/dev/null || true
        mv -f "$tmp_bin" "$cache_bin"
        return 0
    fi
    rm -f "$tmp_bin" 2>/dev/null || true
    return 1
}

rcmd_backend_x11() {
    local key="${1,,}"
    local cmd="$2"
    local pattern="$3"
    local match_mode="${4:-class}"

    local cache_bin
    cache_bin="$(rcmd_x11_cache_bin)"

    if rcmd_x11_build 0 && [ -x "$cache_bin" ]; then
        exec "$cache_bin" --run "$key" "$cmd" "$pattern" "$match_mode"
    fi

    local py_bin py_src
    py_bin="$(rcmd_x11_python || true)"
    py_src="$(rcmd_x11_find_asset "x11_engine.py" || true)"
    if [ -n "$py_bin" ] && [ -n "$py_src" ]; then
        exec "$py_bin" -B "$py_src" --run "$key" "$cmd" "$pattern" "$match_mode"
    fi

    echo "Error: rcmd X11 backend requires a C compiler (cc/gcc/clang) or python3." >&2
    if [ -n "$cmd" ]; then
        if declare -f rcmd_launch >/dev/null 2>&1; then
            rcmd_launch "$cmd"
        else
            flock -u 9 2>/dev/null || true
            exec 9>&- 2>/dev/null || true
            nohup bash -c "$cmd" </dev/null >/dev/null 2>&1 &
        fi
    fi
    return 1
}
