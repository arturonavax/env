"""100% user-space (zero-sudo) idempotent service lifecycle manager."""

from __future__ import annotations

import os
import platform
import shutil
import subprocess
import sys
from pathlib import Path
from typing import List, Optional

from .config import default_config_path


def venv_python_path(home: Optional[Path] = None, os_name: Optional[str] = None) -> Path:
    """Return user-space venv Python path for optional hidapi support on macOS/Windows."""
    home_dir = home or Path.home()
    system = (os_name or platform.system()).lower()
    if system == "windows":
        base = Path(os.environ.get("APPDATA", home_dir / "AppData" / "Roaming"))
        return base / "periph-sync" / ".venv" / "Scripts" / "python.exe"
    return home_dir / ".local" / "lib" / "periph-sync" / ".venv" / "bin" / "python3"


def ensure_hid_venv(
    home: Optional[Path] = None,
    os_name: Optional[str] = None,
    run_system_cmds: bool = True,
) -> Optional[str]:
    """Bootstrap user-space venv with 'hidapi' (bundles libhidapi, zero Homebrew/sudo) on macOS/Windows."""
    system = (os_name or platform.system()).lower()
    if system not in ("darwin", "windows") or not run_system_cmds:
        return None
    try:
        import hid  # type: ignore[import-not-found]
        if hasattr(hid, "device"):
            return None
    except ImportError:
        pass

    vpy = venv_python_path(home=home, os_name=system)
    venv_dir = vpy.parent.parent
    if not vpy.exists():
        res = subprocess.run([sys.executable, "-m", "venv", str(venv_dir)], check=False, capture_output=True, text=True)
        if res.returncode != 0:
            return f"hidapi venv skipped ({res.stderr.strip() or 'venv failed'}); use 'role = \"signaler\"' if needed"

    chk = subprocess.run(
        [str(vpy), "-c", "import hid; assert hasattr(hid, 'device')"],
        check=False,
        capture_output=True,
        text=True,
    )
    if chk.returncode == 0:
        return f"hidapi venv ready ({vpy})"

    # Clean up conflicting 'hid' (pyhidapi) package if previously installed, then install 'hidapi'
    subprocess.run([str(vpy), "-m", "pip", "uninstall", "-y", "hid"], check=False, capture_output=True, text=True)
    pip_res = subprocess.run(
        [str(vpy), "-m", "pip", "install", "--quiet", "hidapi"],
        check=False,
        capture_output=True,
        text=True,
    )
    if pip_res.returncode == 0:
        return f"installed 'hidapi' in user venv ({vpy})"
    err = pip_res.stderr.strip().splitlines()[-1] if pip_res.stderr.strip() else "pip failed"
    return f"could not install 'hidapi' automatically ({err}); run 'periph-sync install' online or set 'role = \"signaler\"'"


def _linux_unit_path(home: Path) -> Path:
    return home / ".config" / "systemd" / "user" / "periph-sync.service"


def _macos_plist_path(home: Path) -> Path:
    return home / "Library" / "LaunchAgents" / "com.periph-sync.agent.plist"


def _render_linux_unit(bin_path: Path) -> str:
    return (
        "[Unit]\n"
        "Description=Universal Peripheral Channel Sync Daemon (periph-sync)\n"
        "After=bluetooth.target network-online.target\n\n"
        "[Service]\n"
        "Type=simple\n"
        f"ExecStart={bin_path} run\n"
        "Restart=on-failure\n"
        "RestartSec=3\n\n"
        "[Install]\n"
        "WantedBy=default.target\n"
    )


def _render_macos_plist(bin_path: Path, python_exec: Optional[Path] = None) -> str:
    py_args = (
        f"        <string>{python_exec}</string>\n"
        if python_exec and python_exec.exists()
        else "        <string>/usr/bin/env</string>\n        <string>python3</string>\n"
    )
    return (
        '<?xml version="1.0" encoding="UTF-8"?>\n'
        '<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" '
        '"http://www.apple.com/DTDs/PropertyList-1.0.dtd">\n'
        '<plist version="1.0">\n'
        "<dict>\n"
        "    <key>Label</key>\n"
        "    <string>com.periph-sync.agent</string>\n"
        "    <key>ProgramArguments</key>\n"
        "    <array>\n"
        f"{py_args}"
        f"        <string>{bin_path}</string>\n"
        "        <string>run</string>\n"
        "    </array>\n"
        "    <key>RunAtLoad</key>\n"
        "    <true/>\n"
        "    <key>KeepAlive</key>\n"
        "    <true/>\n"
        "    <key>StandardOutPath</key>\n"
        "    <string>/tmp/periph-sync.out.log</string>\n"
        "    <key>StandardErrorPath</key>\n"
        "    <string>/tmp/periph-sync.err.log</string>\n"
        "</dict>\n"
        "</plist>\n"
    )


def install_service(
    bin_path: Path,
    config_template: Optional[Path] = None,
    config_path: Optional[Path] = None,
    home: Optional[Path] = None,
    os_name: Optional[str] = None,
    run_system_cmds: bool = True,
    setup_hid_venv: bool = True,
) -> List[str]:
    """Idempotently install user-space config (0600) and user service (zero sudo)."""
    actions: List[str] = []
    home_dir = home or Path.home()
    system = (os_name or platform.system()).lower()
    cfg_dst = config_path or default_config_path()

    if config_template and config_template.exists() and not cfg_dst.exists():
        cfg_dst.parent.mkdir(parents=True, exist_ok=True)
        shutil.copy2(config_template, cfg_dst)
        if os.name == "posix":
            cfg_dst.chmod(0o600)
        actions.append(f"created config template at {cfg_dst} (mode 0600)")
    elif os.name == "posix" and cfg_dst.exists() and (cfg_dst.stat().st_mode & 0o777) != 0o600:
        cfg_dst.chmod(0o600)
        actions.append(f"tightened config permissions at {cfg_dst} to 0600")

    if setup_hid_venv:
        venv_msg = ensure_hid_venv(home=home_dir, os_name=system, run_system_cmds=run_system_cmds)
        if venv_msg:
            actions.append(venv_msg)

    if system == "linux":
        unit = _linux_unit_path(home_dir)
        unit.parent.mkdir(parents=True, exist_ok=True)
        content = _render_linux_unit(bin_path)
        if not unit.exists() or unit.read_text(encoding="utf-8") != content:
            unit.write_text(content, encoding="utf-8")
            actions.append(f"wrote user unit {unit}")
        if run_system_cmds and shutil.which("systemctl"):
            subprocess.run(["systemctl", "--user", "daemon-reload"], check=False)
            subprocess.run(["systemctl", "--user", "enable", "--now", "periph-sync.service"], check=False)
            actions.append("enabled and started systemd --user periph-sync.service")
    elif system == "darwin":
        plist = _macos_plist_path(home_dir)
        plist.parent.mkdir(parents=True, exist_ok=True)
        vpy = venv_python_path(home=home_dir, os_name=system)
        content = _render_macos_plist(bin_path, python_exec=vpy if vpy.exists() else None)
        if not plist.exists() or plist.read_text(encoding="utf-8") != content:
            plist.write_text(content, encoding="utf-8")
            actions.append(f"wrote LaunchAgent {plist}")
        if run_system_cmds and shutil.which("launchctl"):
            uid = os.getuid() if hasattr(os, "getuid") else 501
            subprocess.run(["launchctl", "bootout", f"gui/{uid}", str(plist)], check=False, stderr=subprocess.DEVNULL)
            subprocess.run(["launchctl", "bootstrap", f"gui/{uid}", str(plist)], check=False)
            actions.append("loaded user LaunchAgent com.periph-sync.agent")
    elif system == "windows":
        if run_system_cmds and shutil.which("powershell"):
            vpy = venv_python_path(home=home_dir, os_name=system)
            py_exe = str(vpy) if vpy.exists() else "python.exe"
            cmd = (
                f'$Action = New-ScheduledTaskAction -Execute "{py_exe}" -Argument \'"{bin_path}" run\'; '
                '$Trigger = New-ScheduledTaskTrigger -AtLogOn; '
                '$Settings = New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries; '
                'Register-ScheduledTask -TaskName "PeriphSync" -Action $Action -Trigger $Trigger -Settings $Settings -Force'
            )
            subprocess.run(["powershell", "-NoProfile", "-Command", cmd], check=False)
            actions.append("registered user Scheduled Task PeriphSync")
    return actions


def disable_service(
    home: Optional[Path] = None,
    os_name: Optional[str] = None,
    run_system_cmds: bool = True,
) -> List[str]:
    """Stop and disable the user-space service without removing config or files."""
    actions: List[str] = []
    home_dir = home or Path.home()
    system = (os_name or platform.system()).lower()

    if system == "linux" and run_system_cmds and shutil.which("systemctl"):
        subprocess.run(["systemctl", "--user", "disable", "--now", "periph-sync.service"], check=False)
        actions.append("disabled and stopped systemd --user periph-sync.service")
    elif system == "darwin" and run_system_cmds and shutil.which("launchctl"):
        plist = _macos_plist_path(home_dir)
        uid = os.getuid() if hasattr(os, "getuid") else 501
        subprocess.run(["launchctl", "bootout", f"gui/{uid}", str(plist)], check=False, stderr=subprocess.DEVNULL)
        actions.append("unloaded LaunchAgent com.periph-sync.agent")
    elif system == "windows" and run_system_cmds and shutil.which("powershell"):
        subprocess.run(
            ["powershell", "-NoProfile", "-Command", 'Disable-ScheduledTask -TaskName "PeriphSync" -ErrorAction SilentlyContinue; Stop-ScheduledTask -TaskName "PeriphSync" -ErrorAction SilentlyContinue'],
            check=False,
        )
        actions.append("disabled user Scheduled Task PeriphSync")
    return actions


def uninstall_service(
    purge_config: bool = False,
    config_path: Optional[Path] = None,
    home: Optional[Path] = None,
    os_name: Optional[str] = None,
    run_system_cmds: bool = True,
) -> List[str]:
    """Disable, stop, and remove user-space service artifacts (and config if purge_config=True)."""
    actions = disable_service(home=home, os_name=os_name, run_system_cmds=run_system_cmds)
    home_dir = home or Path.home()
    system = (os_name or platform.system()).lower()

    if system == "linux":
        unit = _linux_unit_path(home_dir)
        if unit.exists():
            unit.unlink()
            actions.append(f"removed {unit}")
        if run_system_cmds and shutil.which("systemctl"):
            subprocess.run(["systemctl", "--user", "daemon-reload"], check=False)
    elif system == "darwin":
        plist = _macos_plist_path(home_dir)
        if plist.exists():
            plist.unlink()
            actions.append(f"removed {plist}")
    elif system == "windows" and run_system_cmds and shutil.which("powershell"):
        subprocess.run(
            ["powershell", "-NoProfile", "-Command", 'Unregister-ScheduledTask -TaskName "PeriphSync" -Confirm:$false -ErrorAction SilentlyContinue'],
            check=False,
        )
        actions.append("unregistered user Scheduled Task PeriphSync")

    if purge_config:
        cfg_dst = config_path or default_config_path()
        if cfg_dst.exists():
            cfg_dst.unlink()
            actions.append(f"removed config {cfg_dst}")
    return actions


def restart_service(
    home: Optional[Path] = None,
    os_name: Optional[str] = None,
    run_system_cmds: bool = True,
) -> List[str]:
    """Restart user-space service cleanly to reload config.toml (zero sudo)."""
    actions: List[str] = []
    home_dir = home or Path.home()
    system = (os_name or platform.system()).lower()

    if system == "linux" and run_system_cmds and shutil.which("systemctl"):
        subprocess.run(["systemctl", "--user", "daemon-reload"], check=False)
        subprocess.run(["systemctl", "--user", "restart", "periph-sync.service"], check=False)
        actions.append("restarted systemd --user periph-sync.service")
    elif system == "darwin" and run_system_cmds and shutil.which("launchctl"):
        uid = os.getuid() if hasattr(os, "getuid") else 501
        res = subprocess.run(
            ["launchctl", "kickstart", "-k", f"gui/{uid}/com.periph-sync.agent"],
            check=False,
            capture_output=True,
            text=True,
        )
        if res.returncode != 0:
            plist = _macos_plist_path(home_dir)
            if plist.exists():
                subprocess.run(["launchctl", "bootstrap", f"gui/{uid}", str(plist)], check=False)
                actions.append("bootstrapped user LaunchAgent com.periph-sync.agent")
        else:
            actions.append("restarted user LaunchAgent com.periph-sync.agent")
    elif system == "windows" and run_system_cmds and shutil.which("powershell"):
        subprocess.run(
            [
                "powershell",
                "-NoProfile",
                "-Command",
                'Stop-ScheduledTask -TaskName "PeriphSync" -ErrorAction SilentlyContinue; Start-ScheduledTask -TaskName "PeriphSync"',
            ],
            check=False,
        )
        actions.append("restarted user Scheduled Task PeriphSync")
    return actions


def service_status(home: Optional[Path] = None, os_name: Optional[str] = None) -> str:
    """Return human-readable user-space service status."""
    home_dir = home or Path.home()
    system = (os_name or platform.system()).lower()

    if system == "linux":
        unit = _linux_unit_path(home_dir)
        if not unit.exists():
            return f"not installed ({unit} missing)"
        if shutil.which("systemctl"):
            res = subprocess.run(
                ["systemctl", "--user", "is-active", "periph-sync.service"],
                capture_output=True,
                text=True,
                check=False,
            )
            state = res.stdout.strip() or res.stderr.strip() or "inactive"
            return f"installed ({unit}), state={state}"
        return f"installed ({unit})"

    if system == "darwin":
        plist = _macos_plist_path(home_dir)
        return f"{'installed' if plist.exists() else 'not installed'} ({plist})"

    return "user Scheduled Task (PeriphSync)"
