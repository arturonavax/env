#!/usr/bin/env python3
"""
x11_engine.py - Pure-stdlib Python 3 X11 fallback engine for rcmd.

Uses ctypes + libX11.so.6 (zero external Python dependencies).
Mirrors x11_engine.c: non-focusing sister window restacking, real server
timestamp acquisition, single _NET_ACTIVE_WINDOW activation, stable cycling,
dynamic letter matching, and FD-safe detached app launching.
"""

import ctypes
import ctypes.util
import fcntl
import os
import re
import subprocess
import sys
import time


# ---------------------------------------------------------------------------
# X11 ctypes definitions (LP64 Linux ABI)
# ---------------------------------------------------------------------------
c_int = ctypes.c_int
c_uint = ctypes.c_uint
c_long = ctypes.c_long
c_ulong = ctypes.c_ulong
c_char_p = ctypes.c_char_p
c_void_p = ctypes.c_void_p
c_uchar_p = ctypes.POINTER(ctypes.c_ubyte)

Window = c_ulong
Atom = c_ulong
Time = c_ulong
Bool = c_int
Status = c_int

False_ = 0
True_ = 1
None_ = 0
AnyPropertyType = 0
PropModeAppend = 2
Above = 0
CWSibling = 1 << 5
CWStackMode = 1 << 6
PropertyChangeMask = 1 << 22
SubstructureNotifyMask = 1 << 19
SubstructureRedirectMask = 1 << 20
ConfigureRequest = 23
PropertyNotify = 28
ClientMessage = 33

XA_ATOM = 4
XA_CARDINAL = 6
XA_STRING = 31
XA_WINDOW = 33
STICKY_DESKTOP = 0xFFFFFFFF


class XConfigureRequestEvent(ctypes.Structure):
    _fields_ = [
        ("type", c_int),
        ("serial", c_ulong),
        ("send_event", Bool),
        ("display", c_void_p),
        ("parent", Window),
        ("window", Window),
        ("x", c_int),
        ("y", c_int),
        ("width", c_int),
        ("height", c_int),
        ("border_width", c_int),
        ("above", Window),
        ("detail", c_int),
        ("value_mask", c_ulong),
    ]


class XPropertyEvent(ctypes.Structure):
    _fields_ = [
        ("type", c_int),
        ("serial", c_ulong),
        ("send_event", Bool),
        ("display", c_void_p),
        ("window", Window),
        ("atom", Atom),
        ("time", Time),
        ("state", c_int),
    ]


class _ClientMessageData(ctypes.Union):
    _fields_ = [
        ("b", ctypes.c_char * 20),
        ("s", ctypes.c_short * 10),
        ("l", c_long * 5),
    ]


class XClientMessageEvent(ctypes.Structure):
    _fields_ = [
        ("type", c_int),
        ("serial", c_ulong),
        ("send_event", Bool),
        ("display", c_void_p),
        ("window", Window),
        ("message_type", Atom),
        ("format", c_int),
        ("data", _ClientMessageData),
    ]


class XEvent(ctypes.Union):
    _fields_ = [
        ("type", c_int),
        ("xconfigurerequest", XConfigureRequestEvent),
        ("xproperty", XPropertyEvent),
        ("xclient", XClientMessageEvent),
        ("pad", c_long * 24),
    ]


XErrorHandler = ctypes.CFUNCTYPE(c_int, c_void_p, c_void_p)


def load_x11():
    lib_name = ctypes.util.find_library("X11") or "libX11.so.6"
    lib = ctypes.CDLL(lib_name)

    lib.XOpenDisplay.argtypes = [c_char_p]
    lib.XOpenDisplay.restype = c_void_p

    lib.XCloseDisplay.argtypes = [c_void_p]
    lib.XCloseDisplay.restype = c_int

    lib.XDefaultRootWindow.argtypes = [c_void_p]
    lib.XDefaultRootWindow.restype = Window

    lib.XSetErrorHandler.argtypes = [XErrorHandler]
    lib.XSetErrorHandler.restype = c_void_p

    lib.XInternAtoms.argtypes = [
        c_void_p,
        ctypes.POINTER(c_char_p),
        c_int,
        Bool,
        ctypes.POINTER(Atom),
    ]
    lib.XInternAtoms.restype = Status

    lib.XGetWindowProperty.argtypes = [
        c_void_p,
        Window,
        Atom,
        c_long,
        c_long,
        Bool,
        Atom,
        ctypes.POINTER(Atom),
        ctypes.POINTER(c_int),
        ctypes.POINTER(c_ulong),
        ctypes.POINTER(c_ulong),
        ctypes.POINTER(c_uchar_p),
    ]
    lib.XGetWindowProperty.restype = c_int

    lib.XFree.argtypes = [c_void_p]
    lib.XFree.restype = c_int

    lib.XCreateSimpleWindow.argtypes = [
        c_void_p,
        Window,
        c_int,
        c_int,
        c_uint,
        c_uint,
        c_uint,
        c_ulong,
        c_ulong,
    ]
    lib.XCreateSimpleWindow.restype = Window

    lib.XSelectInput.argtypes = [c_void_p, Window, c_long]
    lib.XSelectInput.restype = c_int

    lib.XChangeProperty.argtypes = [
        c_void_p,
        Window,
        Atom,
        Atom,
        c_int,
        c_int,
        ctypes.c_char_p,
        c_int,
    ]
    lib.XChangeProperty.restype = c_int

    lib.XWindowEvent.argtypes = [c_void_p, Window, c_long, ctypes.POINTER(XEvent)]
    lib.XWindowEvent.restype = c_int

    lib.XDestroyWindow.argtypes = [c_void_p, Window]
    lib.XDestroyWindow.restype = c_int

    lib.XSendEvent.argtypes = [c_void_p, Window, Bool, c_long, ctypes.POINTER(XEvent)]
    lib.XSendEvent.restype = Status

    lib.XFlush.argtypes = [c_void_p]
    lib.XFlush.restype = c_int

    lib.XSync.argtypes = [c_void_p, Bool]
    lib.XSync.restype = c_int

    return lib


ATOM_NAMES = [
    "_NET_SUPPORTED",
    "_NET_ACTIVE_WINDOW",
    "_NET_CLIENT_LIST",
    "_NET_CLIENT_LIST_STACKING",
    "_NET_CURRENT_DESKTOP",
    "_NET_RESTACK_WINDOW",
    "_NET_WM_DESKTOP",
    "_NET_WM_NAME",
    "UTF8_STRING",
    "_NET_WM_PID",
    "_NET_WM_WINDOW_TYPE",
    "_NET_WM_WINDOW_TYPE_DESKTOP",
    "_NET_WM_WINDOW_TYPE_DOCK",
    "_NET_WM_WINDOW_TYPE_TOOLBAR",
    "_NET_WM_WINDOW_TYPE_MENU",
    "_NET_WM_WINDOW_TYPE_SPLASH",
    "_NET_WM_STATE",
    "_NET_WM_STATE_HIDDEN",
    "_NET_WM_STATE_SKIP_TASKBAR",
    "_NET_WM_STATE_ABOVE",
    "_NET_WM_STATE_BELOW",
    "_NET_WM_STATE_FULLSCREEN",
    "_NET_WM_STATE_SHADED",
    "WM_CLASS",
    "WM_NAME",
]

STATE_HIDDEN = 1 << 0
STATE_SKIP_TASKBAR = 1 << 1
STATE_ABOVE = 1 << 2
STATE_BELOW = 1 << 3
STATE_FULLSCREEN = 1 << 4
STATE_SHADED = 1 << 5

LAYER_BELOW = 0
LAYER_NORMAL = 1
LAYER_ABOVE = 2
LAYER_FULLSCREEN = 3
LAYER_SYSTEM = 4


# ---------------------------------------------------------------------------
# Locking & detached launch
# ---------------------------------------------------------------------------
def acquire_lock():
    rt = os.environ.get("XDG_RUNTIME_DIR") or "/tmp"
    path = os.path.join(rt, "rcmd.lock")
    try:
        fd = os.open(path, os.O_CREAT | os.O_RDWR | os.O_CLOEXEC, 0o600)
    except OSError:
        return None
    for _ in range(50):
        try:
            fcntl.flock(fd, fcntl.LOCK_EX | fcntl.LOCK_NB)
            return fd
        except BlockingIOError:
            time.sleep(0.002)
        except OSError:
            break
    return fd


def release_lock(fd):
    if fd is not None:
        try:
            fcntl.flock(fd, fcntl.LOCK_UN)
        except OSError:
            pass
        try:
            os.close(fd)
        except OSError:
            pass


def launch_detached(key, cmd):
    if not cmd:
        return
    rt = os.environ.get("XDG_RUNTIME_DIR") or "/tmp"
    tag = re.sub(r"[^a-zA-Z0-9_-]", "_", key or cmd)[:120]
    ts_path = os.path.join(rt, f"rcmd_launch_{tag}.ts")
    now_ms = int(time.monotonic() * 1000)
    try:
        fd = os.open(ts_path, os.O_CREAT | os.O_RDWR | os.O_CLOEXEC, 0o600)
        try:
            raw = os.read(fd, 64).decode("ascii", "ignore").strip()
            if raw and (now_ms - int(raw)) < 600:
                return
        except (ValueError, OSError):
            pass
        os.lseek(fd, 0, os.SEEK_SET)
        os.ftruncate(fd, 0)
        os.write(fd, f"{now_ms}\n".encode("ascii"))
    except OSError:
        pass
    finally:
        try:
            os.close(fd)
        except Exception:
            pass

    try:
        subprocess.Popen(
            ["/bin/bash", "-c", cmd],
            stdin=subprocess.DEVNULL,
            stdout=subprocess.DEVNULL,
            stderr=subprocess.DEVNULL,
            start_new_session=True,
            close_fds=True,
        )
    except OSError:
        pass


# ---------------------------------------------------------------------------
# Config lookup
# ---------------------------------------------------------------------------
def find_config_path():
    env_cfg = os.environ.get("RCMD_CONFIG", "")
    if env_cfg and os.path.isfile(env_cfg):
        return env_cfg
    xdg = os.environ.get("XDG_CONFIG_HOME") or os.path.join(os.path.expanduser("~"), ".config")
    for p in (
        os.path.join(xdg, "rcmd", "rcmd.conf"),
        os.path.join(os.path.expanduser("~"), ".config", "rcmd.conf"),
        os.path.join(os.path.dirname(os.path.abspath(__file__)), "rcmd.conf"),
    ):
        if os.path.isfile(p):
            return p
    return ""


def lookup_key_in_config(key):
    cfg = find_config_path()
    if not cfg:
        return None
    key_l = key.lower()
    try:
        with open(cfg, "r", encoding="utf-8", errors="replace") as fp:
            for raw in fp:
                line = raw.strip()
                if not line or line.startswith("#"):
                    continue
                parts = [p.strip() for p in line.split("|")]
                if len(parts) >= 2 and parts[0].lower() == key_l:
                    cmd = parts[1]
                    pat = parts[2] if len(parts) >= 3 and parts[2] else cmd
                    mode = parts[3] if len(parts) >= 4 and parts[3] else "class"
                    return cmd, pat, mode
    except OSError:
        pass
    return None


# ---------------------------------------------------------------------------
# X11 property & event helpers
# ---------------------------------------------------------------------------
def get_prop_ulongs(lib, dpy, win, prop, req_type):
    actual_type = Atom()
    actual_format = c_int()
    nitems = c_ulong()
    bytes_after = c_ulong()
    data = c_uchar_p()
    rc = lib.XGetWindowProperty(
        dpy,
        win,
        prop,
        0,
        4096,
        False_,
        req_type,
        ctypes.byref(actual_type),
        ctypes.byref(actual_format),
        ctypes.byref(nitems),
        ctypes.byref(bytes_after),
        ctypes.byref(data),
    )
    if rc != 0 or not data or actual_format.value != 32 or nitems.value == 0:
        if data:
            lib.XFree(data)
        return []
    arr = ctypes.cast(data, ctypes.POINTER(c_ulong))
    res = [arr[i] for i in range(nitems.value)]
    lib.XFree(data)
    return res


def get_prop_bytes(lib, dpy, win, prop, req_type):
    actual_type = Atom()
    actual_format = c_int()
    nitems = c_ulong()
    bytes_after = c_ulong()
    data = c_uchar_p()
    rc = lib.XGetWindowProperty(
        dpy,
        win,
        prop,
        0,
        1024,
        False_,
        req_type,
        ctypes.byref(actual_type),
        ctypes.byref(actual_format),
        ctypes.byref(nitems),
        ctypes.byref(bytes_after),
        ctypes.byref(data),
    )
    if rc != 0 or not data or actual_format.value != 8 or nitems.value == 0:
        if data:
            lib.XFree(data)
        return b""
    res = ctypes.string_at(data, nitems.value)
    lib.XFree(data)
    return res


def get_wm_class(lib, dpy, win, atom_wm_class):
    raw = get_prop_bytes(lib, dpy, win, atom_wm_class, XA_STRING)
    if not raw:
        return "", "", ""
    parts = raw.split(b"\x00")
    inst = parts[0].decode("utf-8", "replace") if len(parts) >= 1 else ""
    cls = parts[1].decode("utf-8", "replace") if len(parts) >= 2 else ""
    return inst, cls, f"{inst}.{cls}"


def get_window_title(lib, dpy, win, atoms):
    for prop, req in (
        (atoms["_NET_WM_NAME"], atoms["UTF8_STRING"]),
        (atoms["_NET_WM_NAME"], AnyPropertyType),
        (atoms["WM_NAME"], AnyPropertyType),
    ):
        raw = get_prop_bytes(lib, dpy, win, prop, req)
        if raw:
            return raw.decode("utf-8", "replace")
    return ""


def get_server_timestamp(lib, dpy, helper, atom_wm_name):
    lib.XSelectInput(dpy, helper, PropertyChangeMask)
    lib.XChangeProperty(dpy, helper, atom_wm_name, XA_STRING, 8, PropModeAppend, b"", 0)
    lib.XFlush(dpy)
    ev = XEvent()
    lib.XWindowEvent(dpy, helper, PropertyChangeMask, ctypes.byref(ev))
    return ev.xproperty.time


def send_net_active_window(lib, dpy, root, atom_active, target, ts, cur_active):
    ev = XEvent()
    ev.xclient.type = ClientMessage
    ev.xclient.window = target
    ev.xclient.message_type = atom_active
    ev.xclient.format = 32
    ev.xclient.data.l[0] = 2
    ev.xclient.data.l[1] = ts
    ev.xclient.data.l[2] = cur_active
    ev.xclient.data.l[3] = 0
    ev.xclient.data.l[4] = 0
    lib.XSendEvent(dpy, root, False_, SubstructureRedirectMask | SubstructureNotifyMask, ctypes.byref(ev))


def send_net_current_desktop(lib, dpy, root, atom_cur_desk, desk, ts):
    ev = XEvent()
    ev.xclient.type = ClientMessage
    ev.xclient.window = root
    ev.xclient.message_type = atom_cur_desk
    ev.xclient.format = 32
    ev.xclient.data.l[0] = desk
    ev.xclient.data.l[1] = ts
    lib.XSendEvent(dpy, root, False_, SubstructureRedirectMask | SubstructureNotifyMask, ctypes.byref(ev))


def restack_above(lib, dpy, root, has_net_restack, atom_restack, win, anchor):
    if not win or not anchor or win == anchor:
        return
    ev = XEvent()
    if has_net_restack:
        ev.xclient.type = ClientMessage
        ev.xclient.window = win
        ev.xclient.message_type = atom_restack
        ev.xclient.format = 32
        ev.xclient.data.l[0] = 2
        ev.xclient.data.l[1] = anchor
        ev.xclient.data.l[2] = Above
        ev.xclient.data.l[3] = 0
        ev.xclient.data.l[4] = 0
    else:
        ev.xconfigurerequest.type = ConfigureRequest
        ev.xconfigurerequest.parent = root
        ev.xconfigurerequest.window = win
        ev.xconfigurerequest.above = anchor
        ev.xconfigurerequest.detail = Above
        ev.xconfigurerequest.value_mask = CWSibling | CWStackMode
    lib.XSendEvent(dpy, root, False_, SubstructureRedirectMask | SubstructureNotifyMask, ctypes.byref(ev))


def desktop_matches(win_desk, target_desk):
    return win_desk == target_desk or win_desk == STICKY_DESKTOP or target_desk == STICKY_DESKTOP


def sim_is_immediately_above(sim, w, anchor):
    try:
        return sim.index(w) == sim.index(anchor) + 1
    except ValueError:
        return False


def sim_move_after(sim, w, anchor):
    if anchor not in sim:
        return
    if w in sim:
        sim.remove(w)
    idx = sim.index(anchor)
    sim.insert(idx + 1, w)


def dynamic_win_matches_key(cw, key_lower):
    comm = ""
    if cw["pid"] > 0:
        try:
            with open(f"/proc/{cw['pid']}/comm", "r", encoding="utf-8", errors="replace") as fp:
                comm = fp.read().strip().lower()
        except OSError:
            pass
    for suf in ("-bin", ".real", "-wrapped"):
        if comm.endswith(suf):
            comm = comm[: -len(suf)]
            break

    def strip_prefix(s):
        return re.sub(r"^(gnome-|xfce4-|xfce-|kde-)", "", s, flags=re.IGNORECASE)

    cands = [
        cw["instance"],
        strip_prefix(cw["instance"]),
        cw["cls"],
        strip_prefix(cw["cls"]),
        comm,
        strip_prefix(comm),
    ]

    title = cw["title"]
    if title:
        m = re.split(r" [—\-] ", title)
        if len(m) > 1:
            seg = m[-1].strip()
        else:
            seg = re.sub(r"^\([^)]*\)\s*", "", title)
        if seg:
            cands.append(seg)
            cands.extend(seg.split())

    return any(c and c.lower().startswith(key_lower) for c in cands)


def run_engine(key_in, cmd, pattern_in, mode_in):
    key = (key_in or "").lower()
    pattern = pattern_in or cmd or ""
    mode = (mode_in or "class").lower()

    lib = load_x11()
    lock_fd = acquire_lock()

    dpy = lib.XOpenDisplay(None)
    if not dpy:
        release_lock(lock_fd)
        sys.stderr.write("rcmd: cannot open X11 display\n")
        return 1

    err_cb = XErrorHandler(lambda _d, _e: 0)
    lib.XSetErrorHandler(err_cb)
    root = lib.XDefaultRootWindow(dpy)

    name_arr = (c_char_p * len(ATOM_NAMES))(*(n.encode("ascii") for n in ATOM_NAMES))
    atom_arr = (Atom * len(ATOM_NAMES))()
    lib.XInternAtoms(dpy, name_arr, len(ATOM_NAMES), False_, atom_arr)
    atoms = {name: atom_arr[i] for i, name in enumerate(ATOM_NAMES)}

    sup = get_prop_ulongs(lib, dpy, root, atoms["_NET_SUPPORTED"], XA_ATOM)
    has_net_restack = atoms["_NET_RESTACK_WINDOW"] in sup

    active_list = get_prop_ulongs(lib, dpy, root, atoms["_NET_ACTIVE_WINDOW"], XA_WINDOW)
    active_win = active_list[0] if active_list else 0

    desk_list = get_prop_ulongs(lib, dpy, root, atoms["_NET_CURRENT_DESKTOP"], XA_CARDINAL)
    cur_desktop = desk_list[0] if desk_list else 0

    client_ids = get_prop_ulongs(lib, dpy, root, atoms["_NET_CLIENT_LIST"], XA_WINDOW)
    stack_ids = get_prop_ulongs(lib, dpy, root, atoms["_NET_CLIENT_LIST_STACKING"], XA_WINDOW)
    if not stack_ids:
        stack_ids = list(client_ids)

    if not client_ids:
        lib.XCloseDisplay(dpy)
        if cmd:
            release_lock(lock_fd)
            launch_detached(key, cmd)
        else:
            release_lock(lock_fd)
        return 0

    is_dynamic = (not pattern and not cmd)
    stack_pos = {w: idx for idx, w in enumerate(stack_ids)}
    sys_types = {
        atoms["_NET_WM_WINDOW_TYPE_DESKTOP"],
        atoms["_NET_WM_WINDOW_TYPE_DOCK"],
        atoms["_NET_WM_WINDOW_TYPE_TOOLBAR"],
        atoms["_NET_WM_WINDOW_TYPE_MENU"],
        atoms["_NET_WM_WINDOW_TYPE_SPLASH"],
    }

    clients = []
    by_win = {}
    for w in client_ids:
        inst, cls, ic = get_wm_class(lib, dpy, w, atoms["WM_CLASS"])
        title = get_window_title(lib, dpy, w, atoms)
        wdesk = get_prop_ulongs(lib, dpy, w, atoms["_NET_WM_DESKTOP"], XA_CARDINAL)
        desk = wdesk[0] if wdesk else cur_desktop
        pid = 0
        if is_dynamic:
            wpid = get_prop_ulongs(lib, dpy, w, atoms["_NET_WM_PID"], XA_CARDINAL)
            pid = wpid[0] if wpid else 0

        wtypes = get_prop_ulongs(lib, dpy, w, atoms["_NET_WM_WINDOW_TYPE"], XA_ATOM)
        is_system = any(t in sys_types for t in wtypes)
        if not wtypes and desk == STICKY_DESKTOP:
            if re.search(r"(panel|desktop|dock|tray)", ic, re.IGNORECASE):
                is_system = True

        states = get_prop_ulongs(lib, dpy, w, atoms["_NET_WM_STATE"], XA_ATOM)
        st = 0
        for s in states:
            if s == atoms["_NET_WM_STATE_HIDDEN"]:
                st |= STATE_HIDDEN
            elif s == atoms["_NET_WM_STATE_SKIP_TASKBAR"]:
                st |= STATE_SKIP_TASKBAR
            elif s == atoms["_NET_WM_STATE_ABOVE"]:
                st |= STATE_ABOVE
            elif s == atoms["_NET_WM_STATE_BELOW"]:
                st |= STATE_BELOW
            elif s == atoms["_NET_WM_STATE_FULLSCREEN"]:
                st |= STATE_FULLSCREEN
            elif s == atoms["_NET_WM_STATE_SHADED"]:
                st |= STATE_SHADED

        if is_system:
            layer = LAYER_SYSTEM
        elif st & STATE_FULLSCREEN:
            layer = LAYER_FULLSCREEN
        elif st & STATE_ABOVE:
            layer = LAYER_ABOVE
        elif st & STATE_BELOW:
            layer = LAYER_BELOW
        else:
            layer = LAYER_NORMAL

        cw = {
            "win": w,
            "instance": inst,
            "cls": cls,
            "instance_class": ic,
            "title": title,
            "desktop": desk,
            "pid": pid,
            "state": st,
            "layer": layer,
            "is_system": is_system,
            "stack_idx": stack_pos.get(w, -1),
        }
        clients.append(cw)
        by_win[w] = cw

    matched = []
    if is_dynamic:
        if key:
            chosen = None
            for p_idx in range(4):
                want_hidden = p_idx >= 2
                want_cur = p_idx % 2 == 0
                for sw in reversed(stack_ids):
                    cw = by_win.get(sw)
                    if not cw or cw["is_system"] or (cw["state"] & STATE_SKIP_TASKBAR):
                        continue
                    is_hid = bool(cw["state"] & STATE_HIDDEN)
                    on_cur = desktop_matches(cw["desktop"], cur_desktop)
                    if is_hid != want_hidden or (want_cur and not on_cur):
                        continue
                    if dynamic_win_matches_key(cw, key):
                        chosen = cw
                        break
                if chosen:
                    break
            if chosen:
                target_ic = chosen["instance_class"].lower()
                matched = [
                    c for c in clients
                    if not c["is_system"] and target_ic and c["instance_class"].lower() == target_ic
                ] or [chosen]
    else:
        try:
            rx = re.compile(pattern, re.IGNORECASE)
        except re.error:
            rx = None
        pat_l = pattern.lower()
        for cw in clients:
            if cw["is_system"]:
                continue
            hay = cw["title"] if mode == "title" else cw["instance_class"]
            hit = bool(rx.search(hay)) if rx else (pat_l in hay.lower())
            if hit:
                matched.append(cw)

    if not matched:
        lib.XCloseDisplay(dpy)
        release_lock(lock_fd)
        if not is_dynamic and cmd:
            launch_detached(key, cmd)
        return 0

    matched_wins = {c["win"] for c in matched}
    active_idx = next((i for i, c in enumerate(matched) if c["win"] == active_win), -1)

    if active_idx >= 0:
        if len(matched) == 1:
            cw = matched[0]
            on_cur = desktop_matches(cw["desktop"], cur_desktop)
            topmost = True
            for sw in reversed(stack_ids):
                if sw == cw["win"]:
                    break
                other = by_win.get(sw)
                if other and not other["is_system"] and not (other["state"] & STATE_HIDDEN):
                    if desktop_matches(other["desktop"], cur_desktop) and other["layer"] == cw["layer"]:
                        topmost = False
                        break
            if not (cw["state"] & (STATE_HIDDEN | STATE_SHADED)) and on_cur and topmost:
                lib.XCloseDisplay(dpy)
                release_lock(lock_fd)
                return 0

        target = matched[(active_idx + 1) % len(matched)]
        helper = lib.XCreateSimpleWindow(dpy, root, -1, -1, 1, 1, 0, 0, 0)
        ts = get_server_timestamp(lib, dpy, helper, atoms["WM_NAME"])
        if target["desktop"] != cur_desktop and target["desktop"] != STICKY_DESKTOP:
            send_net_current_desktop(lib, dpy, root, atoms["_NET_CURRENT_DESKTOP"], target["desktop"], ts)
        send_net_active_window(lib, dpy, root, atoms["_NET_ACTIVE_WINDOW"], target["win"], ts, active_win)
        lib.XSync(dpy, False_)
        lib.XDestroyWindow(dpy, helper)
        lib.XCloseDisplay(dpy)
        release_lock(lock_fd)
        return 0

    # Coming from another app: 4-tier MRU target selection
    target = None
    for p_idx in range(4):
        want_hidden = p_idx >= 2
        want_cur = p_idx % 2 == 0
        cands = [
            c for c in matched
            if bool(c["state"] & STATE_HIDDEN) == want_hidden
            and (not want_cur or desktop_matches(c["desktop"], cur_desktop))
        ]
        if cands:
            target = max(cands, key=lambda c: c["stack_idx"])
            break
    if target is None:
        target = matched[0]

    eff_desk = target["desktop"] if target["desktop"] != STICKY_DESKTOP else cur_desktop
    sisters = []
    for sw in stack_ids:
        if sw == target["win"] or sw not in matched_wins:
            continue
        cw = by_win.get(sw)
        if cw and not (cw["state"] & STATE_HIDDEN) and cw["layer"] == LAYER_NORMAL:
            if desktop_matches(cw["desktop"], eff_desk):
                sisters.append(cw)

    active_cw = by_win.get(active_win)
    active_is_fs = bool(active_cw and (active_cw["state"] & STATE_FULLSCREEN))
    active_on_eff = bool(active_cw and desktop_matches(active_cw["desktop"], eff_desk))

    sim_stack = list(stack_ids)
    helper = lib.XCreateSimpleWindow(dpy, root, -1, -1, 1, 1, 0, 0, 0)
    ts = get_server_timestamp(lib, dpy, helper, atoms["WM_NAME"])

    if target["desktop"] != cur_desktop and target["desktop"] != STICKY_DESKTOP:
        send_net_current_desktop(lib, dpy, root, atoms["_NET_CURRENT_DESKTOP"], target["desktop"], ts)

    def find_normal_anchor():
        for sw in reversed(stack_ids):
            if sw in matched_wins:
                continue
            cw = by_win.get(sw)
            if cw and not cw["is_system"] and not (cw["state"] & STATE_HIDDEN):
                if cw["layer"] == LAYER_NORMAL and desktop_matches(cw["desktop"], eff_desk):
                    return sw
        return 0

    if not active_is_fs:
        anchor = find_normal_anchor()
        if sisters and anchor:
            for s in sisters:
                s_win = s["win"]
                if s_win != anchor and not sim_is_immediately_above(sim_stack, s_win, anchor):
                    restack_above(lib, dpy, root, has_net_restack, atoms["_NET_RESTACK_WINDOW"], s_win, anchor)
                    sim_move_after(sim_stack, s_win, anchor)
                anchor = s_win
        send_net_active_window(lib, dpy, root, atoms["_NET_ACTIVE_WINDOW"], target["win"], ts, active_win)
    else:
        send_net_active_window(lib, dpy, root, atoms["_NET_ACTIVE_WINDOW"], target["win"], ts, active_win)
        anchor = active_win if active_on_eff else find_normal_anchor()
        if sisters and anchor:
            if active_on_eff:
                top_norm = next(
                    (sw for sw in reversed(sim_stack) if by_win.get(sw, {}).get("layer") == LAYER_NORMAL),
                    0,
                )
                if top_norm and top_norm != active_win:
                    sim_move_after(sim_stack, active_win, top_norm)
                sim_move_after(sim_stack, target["win"], active_win)
            for s in sisters:
                s_win = s["win"]
                if s_win != anchor and not sim_is_immediately_above(sim_stack, s_win, anchor):
                    restack_above(lib, dpy, root, has_net_restack, atoms["_NET_RESTACK_WINDOW"], s_win, anchor)
                    sim_move_after(sim_stack, s_win, anchor)
                anchor = s_win
            send_net_active_window(lib, dpy, root, atoms["_NET_ACTIVE_WINDOW"], target["win"], ts, active_win)

    lib.XSync(dpy, False_)
    lib.XDestroyWindow(dpy, helper)
    lib.XCloseDisplay(dpy)
    release_lock(lock_fd)
    return 0


def main():
    args = sys.argv[1:]
    if len(args) >= 1 and args[0] == "--run":
        key = args[1] if len(args) > 1 else ""
        cmd = args[2] if len(args) > 2 else ""
        pat = args[3] if len(args) > 3 else ""
        mode = args[4] if len(args) > 4 else "class"
        return run_engine(key, cmd, pat, mode)

    if len(args) >= 2 and args[0] == "--dispatch":
        if len(args) >= 3:
            return run_engine("", args[1], args[2], args[3] if len(args) >= 4 else "class")
        inp = args[1]
        found = lookup_key_in_config(inp)
        if found:
            return run_engine(inp, found[0], found[1], found[2])
        if len(inp) == 1:
            return run_engine(inp, "", "", "class")
        return run_engine("", inp, inp, "class")

    sys.stderr.write(f"Usage: {sys.argv[0]} --dispatch <arg1> [arg2] [arg3] | --run <key> <cmd> <pat> <mode>\n")
    return 2


if __name__ == "__main__":
    sys.exit(main())
