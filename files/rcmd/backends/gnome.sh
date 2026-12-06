#!/usr/bin/env bash
# ==============================================================================
# rcmd backend: GNOME Shell (Wayland / X11 via D-Bus)
# ==============================================================================
# Communicates with rcmd-shell extension (or run-or-raise fallback) to focus,
# cycle, or launch applications natively in Mutter / GNOME Shell.
#
# Supports:
# 1. Configured mode (cmd, pattern, match_mode).
# 2. Dynamic mode (unconfigured letter shortcut: focuses open app starting with that letter).
# ==============================================================================

rcmd_backend_gnome() {
    local key="${1,,}"
    local cmd="$2"
    local pattern="${3:-$cmd}"
    local match_mode="${4:-class}"

    # --------------------------------------------------------------------------
    # 1. Primary: rcmd-shell Extension (dev.arturonavax.rcmd / org.gnome.Shell)
    # --------------------------------------------------------------------------
    local dbus_ok=0
    for attempt in 1 2; do
        if command -v busctl >/dev/null 2>&1; then
            if busctl --user call dev.arturonavax.rcmd \
                /dev/arturonavax/rcmd \
                dev.arturonavax.rcmd \
                Trigger ssss "$key" "$cmd" "$pattern" "$match_mode" >/dev/null 2>&1; then
                dbus_ok=1
                break
            fi

            if busctl --user call org.gnome.Shell \
                /dev/arturonavax/rcmd \
                dev.arturonavax.rcmd \
                Trigger ssss "$key" "$cmd" "$pattern" "$match_mode" >/dev/null 2>&1; then
                dbus_ok=1
                break
            fi
        elif command -v gdbus >/dev/null 2>&1; then
            if gdbus call --session \
                --dest dev.arturonavax.rcmd \
                --object-path /dev/arturonavax/rcmd \
                --method dev.arturonavax.rcmd.Trigger "$key" "$cmd" "$pattern" "$match_mode" >/dev/null 2>&1; then
                dbus_ok=1
                break
            fi

            if gdbus call --session \
                --dest org.gnome.Shell \
                --object-path /dev/arturonavax/rcmd \
                --method dev.arturonavax.rcmd.Trigger "$key" "$cmd" "$pattern" "$match_mode" >/dev/null 2>&1; then
                dbus_ok=1
                break
            fi
        fi

        # If first attempt failed, ensure extension is enabled and retry once
        if [ "$attempt" -eq 1 ] && command -v gnome-extensions >/dev/null 2>&1; then
            gnome-extensions enable rcmd-shell@arturonavax.dev >/dev/null 2>&1 || :
            sleep 0.1
        fi
    done

    if [ "$dbus_ok" -eq 1 ]; then
        return 0
    fi

    # --------------------------------------------------------------------------
    # 2. Secondary Fallback: run-or-raise Extension (org.gnome.Shell.Extensions.RunOrRaise)
    # --------------------------------------------------------------------------
    local ror_line=""
    if [ -n "$pattern" ] || [ -n "$cmd" ]; then
        if [ "$match_mode" = "title" ]; then
            ror_line=",$cmd,,$pattern"
        else
            ror_line=",$cmd,$pattern,"
        fi

        if command -v busctl >/dev/null 2>&1; then
            if busctl --user call org.gnome.Shell \
                /org/gnome/Shell/Extensions/RunOrRaise \
                org.gnome.Shell.Extensions.RunOrRaise \
                Call s "$ror_line" >/dev/null 2>&1; then
                return 0
            fi

            # Legacy GNOME 3/40 run-or-raise path
            local target="${pattern:-$cmd}"
            if busctl --user call org.gnome.Shell \
                /cz/edvard/run_or_raise \
                cz.edvard.run_or_raise \
                Trigger s "$target" >/dev/null 2>&1; then
                return 0
            fi
        elif command -v gdbus >/dev/null 2>&1; then
            if gdbus call --session \
                --dest org.gnome.Shell \
                --object-path /org/gnome/Shell/Extensions/RunOrRaise \
                --method org.gnome.Shell.Extensions.RunOrRaise.Call "$ror_line" >/dev/null 2>&1; then
                return 0
            fi
        fi
    fi

    # --------------------------------------------------------------------------
    # 3. Offline / Pre-Reload Fallback
    # --------------------------------------------------------------------------
    # If the GNOME extension is not active yet (e.g. before logging out and in),
    # launch the app if not running, or warn the user without spamming new windows.
    if [ -n "$cmd" ]; then
        local is_running=0
        local check_target="${pattern:-$cmd}"
        # Extract binary name from check_target
        local bin_target="${check_target%% *}"
        bin_target="${bin_target##*/}"

        if [ -n "$bin_target" ]; then
            if pgrep -f -i "$bin_target" >/dev/null 2>&1 || pgrep -i "$bin_target" >/dev/null 2>&1; then
                is_running=1
            fi
        fi

        if [ "$is_running" -eq 0 ]; then
            if declare -f rcmd_launch >/dev/null 2>&1; then
                rcmd_launch "$cmd"
            else
                flock -u 9 2>/dev/null || true
                exec 9>&- 2>/dev/null || true
                nohup bash -c "$cmd" </dev/null >/dev/null 2>&1 &
            fi
        else
            if command -v notify-send >/dev/null 2>&1; then
                notify-send "rcmd (GNOME)" "Extensión instalada. Cierra e inicia sesión una vez en GNOME para activar el enfoque nativo en Wayland." -u low 2>/dev/null || true
            fi
        fi
    fi
}
