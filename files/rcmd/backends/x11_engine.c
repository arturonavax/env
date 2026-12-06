/*
 * x11_engine.c - Native X11 window switcher engine for rcmd
 *
 * Zero -dev linker dependency: loads libX11.so.6 dynamically via dlopen/dlsym.
 * Supports non-focusing sister window restacking (preserving Alt-Tab MRU order),
 * stable multi-window cycling, dynamic letter matching, and fast config dispatch.
 */

#define _GNU_SOURCE
#include <ctype.h>
#include <dlfcn.h>
#include <errno.h>
#include <fcntl.h>
#include <limits.h>
#include <regex.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <strings.h>
#include <sys/file.h>
#include <sys/stat.h>
#include <sys/types.h>
#include <sys/wait.h>
#include <time.h>
#include <unistd.h>

#if defined(__has_include) && !defined(RCMD_NO_XLIB_HEADERS)
#if __has_include(<X11/Xlib.h>) && __has_include(<X11/Xatom.h>)
#include <X11/Xlib.h>
#include <X11/Xatom.h>
#define RCMD_HAVE_XLIB_HEADERS 1
#endif
#endif

#ifndef RCMD_HAVE_XLIB_HEADERS
typedef struct _XDisplay Display;
typedef unsigned long XID;
typedef XID Window;
typedef unsigned long Atom;
typedef unsigned long Time;
typedef int Bool;
typedef int Status;

#define False 0
#define True 1
#define None 0L
#define AnyPropertyType 0L
#define PropModeAppend 2
#define Above 0
#define CWSibling (1 << 5)
#define CWStackMode (1 << 6)
#define PropertyChangeMask (1L << 22)
#define SubstructureNotifyMask (1L << 19)
#define SubstructureRedirectMask (1L << 20)
#define PropertyNotify 28
#define ClientMessage 33
#define ConfigureRequest 23

#define XA_ATOM ((Atom)4)
#define XA_CARDINAL ((Atom)6)
#define XA_STRING ((Atom)31)
#define XA_WINDOW ((Atom)33)

typedef struct {
    int type;
    unsigned long serial;
    Bool send_event;
    Display *display;
    Window parent;
    Window window;
    int x, y;
    int width, height;
    int border_width;
    Window above;
    int detail;
    unsigned long value_mask;
} XConfigureRequestEvent;

typedef struct {
    int type;
    unsigned long serial;
    Bool send_event;
    Display *display;
    Window window;
    Atom atom;
    Time time;
    int state;
} XPropertyEvent;

typedef struct {
    int type;
    unsigned long serial;
    Bool send_event;
    Display *display;
    Window window;
    Atom message_type;
    int format;
    union {
        char b[20];
        short s[10];
        long l[5];
    } data;
} XClientMessageEvent;

typedef union _XEvent {
    int type;
    XConfigureRequestEvent xconfigurerequest;
    XPropertyEvent xproperty;
    XClientMessageEvent xclient;
    long pad[24];
} XEvent;

typedef struct {
    int x, y;
    int width, height;
    int border_width;
    Window sibling;
    int stack_mode;
} XWindowChanges;

typedef int (*XErrorHandler)(Display *, void *);
#endif /* RCMD_HAVE_XLIB_HEADERS */

/* X11 function pointers loaded from libX11.so.6 */
typedef Display *(*fn_XOpenDisplay)(const char *);
typedef int (*fn_XCloseDisplay)(Display *);
typedef Window (*fn_XDefaultRootWindow)(Display *);
typedef XErrorHandler (*fn_XSetErrorHandler)(XErrorHandler);
typedef Status (*fn_XInternAtoms)(Display *, char **, int, Bool, Atom *);
typedef int (*fn_XGetWindowProperty)(Display *, Window, Atom, long, long, Bool,
                                     Atom, Atom *, int *, unsigned long *,
                                     unsigned long *, unsigned char **);
typedef int (*fn_XFree)(void *);
typedef Window (*fn_XCreateSimpleWindow)(Display *, Window, int, int,
                                         unsigned int, unsigned int,
                                         unsigned int, unsigned long,
                                         unsigned long);
typedef int (*fn_XSelectInput)(Display *, Window, long);
typedef int (*fn_XChangeProperty)(Display *, Window, Atom, Atom, int, int,
                                  const unsigned char *, int);
typedef int (*fn_XWindowEvent)(Display *, Window, long, XEvent *);
typedef int (*fn_XDestroyWindow)(Display *, Window);
typedef Status (*fn_XSendEvent)(Display *, Window, Bool, long, XEvent *);
typedef int (*fn_XFlush)(Display *);
typedef int (*fn_XSync)(Display *, Bool);

typedef struct {
    void *lib;
    fn_XOpenDisplay XOpenDisplay;
    fn_XCloseDisplay XCloseDisplay;
    fn_XDefaultRootWindow XDefaultRootWindow;
    fn_XSetErrorHandler XSetErrorHandler;
    fn_XInternAtoms XInternAtoms;
    fn_XGetWindowProperty XGetWindowProperty;
    fn_XFree XFree;
    fn_XCreateSimpleWindow XCreateSimpleWindow;
    fn_XSelectInput XSelectInput;
    fn_XChangeProperty XChangeProperty;
    fn_XWindowEvent XWindowEvent;
    fn_XDestroyWindow XDestroyWindow;
    fn_XSendEvent XSendEvent;
    fn_XFlush XFlush;
    fn_XSync XSync;
} X11Api;

static X11Api x11;

static int load_x11(void) {
    x11.lib = dlopen("libX11.so.6", RTLD_LAZY);
    if (!x11.lib) return -1;

#define LOAD_SYM(name)                                      \
    do {                                                    \
        void *sym = dlsym(x11.lib, #name);                  \
        if (!sym) return -1;                                \
        memcpy(&x11.name, &sym, sizeof(sym));               \
    } while (0)

    LOAD_SYM(XOpenDisplay);
    LOAD_SYM(XCloseDisplay);
    LOAD_SYM(XDefaultRootWindow);
    LOAD_SYM(XSetErrorHandler);
    LOAD_SYM(XInternAtoms);
    LOAD_SYM(XGetWindowProperty);
    LOAD_SYM(XFree);
    LOAD_SYM(XCreateSimpleWindow);
    LOAD_SYM(XSelectInput);
    LOAD_SYM(XChangeProperty);
    LOAD_SYM(XWindowEvent);
    LOAD_SYM(XDestroyWindow);
    LOAD_SYM(XSendEvent);
    LOAD_SYM(XFlush);
    LOAD_SYM(XSync);
#undef LOAD_SYM
    return 0;
}

static int silent_x_error_handler(Display *dpy,
#ifdef RCMD_HAVE_XLIB_HEADERS
                                  XErrorEvent *ev
#else
                                  void *ev
#endif
) {
    (void)dpy;
    (void)ev;
    return 0;
}

/* Atom indices */
enum {
    A_NET_SUPPORTED = 0,
    A_NET_ACTIVE_WINDOW,
    A_NET_CLIENT_LIST,
    A_NET_CLIENT_LIST_STACKING,
    A_NET_CURRENT_DESKTOP,
    A_NET_RESTACK_WINDOW,
    A_NET_WM_DESKTOP,
    A_NET_WM_NAME,
    A_UTF8_STRING,
    A_NET_WM_PID,
    A_NET_WM_WINDOW_TYPE,
    A_NET_WM_WINDOW_TYPE_DESKTOP,
    A_NET_WM_WINDOW_TYPE_DOCK,
    A_NET_WM_WINDOW_TYPE_TOOLBAR,
    A_NET_WM_WINDOW_TYPE_MENU,
    A_NET_WM_WINDOW_TYPE_SPLASH,
    A_NET_WM_STATE,
    A_NET_WM_STATE_HIDDEN,
    A_NET_WM_STATE_SKIP_TASKBAR,
    A_NET_WM_STATE_ABOVE,
    A_NET_WM_STATE_BELOW,
    A_NET_WM_STATE_FULLSCREEN,
    A_NET_WM_STATE_SHADED,
    A_WM_CLASS,
    A_WM_NAME,
    ATOM_COUNT
};

static const char *ATOM_NAMES[ATOM_COUNT] = {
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
    "WM_NAME"
};

static Atom atoms[ATOM_COUNT];

enum {
    STATE_HIDDEN       = 1 << 0,
    STATE_SKIP_TASKBAR = 1 << 1,
    STATE_ABOVE        = 1 << 2,
    STATE_BELOW        = 1 << 3,
    STATE_FULLSCREEN   = 1 << 4,
    STATE_SHADED       = 1 << 5
};

enum {
    LAYER_BELOW = 0,
    LAYER_NORMAL = 1,
    LAYER_ABOVE = 2,
    LAYER_FULLSCREEN = 3,
    LAYER_SYSTEM = 4
};

#define STICKY_DESKTOP 0xFFFFFFFFUL

typedef struct {
    Window win;
    char *instance;
    char *cls;
    char *instance_class;
    char *title;
    unsigned long desktop;
    unsigned long pid;
    unsigned int state;
    int layer;
    int is_system;
    int stack_idx;
} ClientWin;

/* String helpers */
static void str_to_lower(char *s) {
    if (!s) return;
    for (; *s; s++) {
        *s = (char)tolower((unsigned char)*s);
    }
}

static char *trim_inplace(char *s) {
    if (!s) return s;
    while (*s && isspace((unsigned char)*s)) s++;
    size_t len = strlen(s);
    while (len > 0 && isspace((unsigned char)s[len - 1])) {
        s[--len] = '\0';
    }
    return s;
}

static int ci_contains(const char *haystack, const char *needle) {
    if (!haystack || !needle || !*needle) return 0;
    size_t nlen = strlen(needle);
    for (const char *p = haystack; *p; p++) {
        if (strncasecmp(p, needle, nlen) == 0) return 1;
    }
    return 0;
}

static int ci_starts_with(const char *s, const char *prefix) {
    if (!s || !prefix) return 0;
    size_t plen = strlen(prefix);
    if (plen == 0) return 0;
    return strncasecmp(s, prefix, plen) == 0;
}

/* X11 property helpers */
static int get_prop_atoms(Display *dpy, Window w, Atom prop, Atom req_type,
                          Atom **out, unsigned long *count) {
    Atom actual_type = None;
    int actual_format = 0;
    unsigned long nitems = 0, bytes_after = 0;
    unsigned char *data = NULL;
    *out = NULL;
    *count = 0;
    if (x11.XGetWindowProperty(dpy, w, prop, 0, 4096, False, req_type,
                               &actual_type, &actual_format, &nitems,
                               &bytes_after, &data) != 0) {
        return -1;
    }
    if (!data || actual_format != 32 || nitems == 0) {
        if (data) x11.XFree(data);
        return -1;
    }
    Atom *arr = malloc(nitems * sizeof(Atom));
    if (!arr) {
        x11.XFree(data);
        return -1;
    }
    unsigned long *ldata = (unsigned long *)data;
    for (unsigned long i = 0; i < nitems; i++) {
        arr[i] = (Atom)ldata[i];
    }
    x11.XFree(data);
    *out = arr;
    *count = nitems;
    return 0;
}

static int get_prop_cardinal(Display *dpy, Window w, Atom prop, unsigned long *val) {
    Atom actual_type = None;
    int actual_format = 0;
    unsigned long nitems = 0, bytes_after = 0;
    unsigned char *data = NULL;
    if (x11.XGetWindowProperty(dpy, w, prop, 0, 1, False, XA_CARDINAL,
                               &actual_type, &actual_format, &nitems,
                               &bytes_after, &data) != 0) {
        return -1;
    }
    if (!data || actual_format != 32 || nitems == 0) {
        if (data) x11.XFree(data);
        return -1;
    }
    *val = *(unsigned long *)data;
    x11.XFree(data);
    return 0;
}

static Window get_prop_window(Display *dpy, Window w, Atom prop) {
    Atom actual_type = None;
    int actual_format = 0;
    unsigned long nitems = 0, bytes_after = 0;
    unsigned char *data = NULL;
    if (x11.XGetWindowProperty(dpy, w, prop, 0, 1, False, XA_WINDOW,
                               &actual_type, &actual_format, &nitems,
                               &bytes_after, &data) != 0) {
        return None;
    }
    if (!data || actual_format != 32 || nitems == 0) {
        if (data) x11.XFree(data);
        return None;
    }
    Window res = (Window)(*(unsigned long *)data);
    x11.XFree(data);
    return res;
}

static char *get_prop_string(Display *dpy, Window w, Atom prop, Atom req_type) {
    Atom actual_type = None;
    int actual_format = 0;
    unsigned long nitems = 0, bytes_after = 0;
    unsigned char *data = NULL;
    if (x11.XGetWindowProperty(dpy, w, prop, 0, 1024, False, req_type,
                               &actual_type, &actual_format, &nitems,
                               &bytes_after, &data) != 0) {
        return NULL;
    }
    if (!data || actual_format != 8 || nitems == 0) {
        if (data) x11.XFree(data);
        return NULL;
    }
    char *s = malloc(nitems + 1);
    if (s) {
        memcpy(s, data, nitems);
        s[nitems] = '\0';
    }
    x11.XFree(data);
    return s;
}

static void get_wm_class(Display *dpy, Window w, char **inst, char **cls, char **combined) {
    *inst = NULL;
    *cls = NULL;
    *combined = NULL;

    Atom actual_type = None;
    int actual_format = 0;
    unsigned long nitems = 0, bytes_after = 0;
    unsigned char *data = NULL;
    if (x11.XGetWindowProperty(dpy, w, atoms[A_WM_CLASS], 0, 1024, False,
                               XA_STRING, &actual_type, &actual_format,
                               &nitems, &bytes_after, &data) != 0) {
        *inst = strdup("");
        *cls = strdup("");
        *combined = strdup("");
        return;
    }
    if (!data || actual_format != 8 || nitems == 0) {
        if (data) x11.XFree(data);
        *inst = strdup("");
        *cls = strdup("");
        *combined = strdup("");
        return;
    }

    const char *p1 = (const char *)data;
    size_t len1 = strnlen(p1, nitems);
    const char *p2 = "";
    size_t len2 = 0;
    if (len1 + 1 < nitems) {
        p2 = (const char *)data + len1 + 1;
        len2 = strnlen(p2, nitems - len1 - 1);
    }

    *inst = strndup(p1, len1);
    *cls = strndup(p2, len2);
    size_t clen = len1 + 1 + len2 + 1;
    *combined = malloc(clen);
    if (*combined) {
        snprintf(*combined, clen, "%s.%s", *inst ? *inst : "", *cls ? *cls : "");
    }
    x11.XFree(data);
}

static char *get_window_title(Display *dpy, Window w) {
    char *t = get_prop_string(dpy, w, atoms[A_NET_WM_NAME], atoms[A_UTF8_STRING]);
    if (t && *t) return t;
    free(t);
    t = get_prop_string(dpy, w, atoms[A_NET_WM_NAME], AnyPropertyType);
    if (t && *t) return t;
    free(t);
    t = get_prop_string(dpy, w, atoms[A_WM_NAME], AnyPropertyType);
    if (t) return t;
    return strdup("");
}

/* Lock & detached launch */
static int lock_fd = -1;

static void acquire_lock(void) {
    const char *rt = getenv("XDG_RUNTIME_DIR");
    if (!rt || !*rt) rt = "/tmp";
    char path[PATH_MAX];
    snprintf(path, sizeof(path), "%s/rcmd.lock", rt);
    lock_fd = open(path, O_CREAT | O_RDWR | O_CLOEXEC, 0600);
    if (lock_fd < 0) return;

    for (int i = 0; i < 50; i++) {
        if (flock(lock_fd, LOCK_EX | LOCK_NB) == 0) {
            return;
        }
        if (errno != EWOULDBLOCK) break;
        struct timespec ts = { 0, 2000000L }; /* 2ms */
        nanosleep(&ts, NULL);
    }
}

static void release_lock(void) {
    if (lock_fd >= 0) {
        flock(lock_fd, LOCK_UN);
        close(lock_fd);
        lock_fd = -1;
    }
}

static uint64_t monotonic_ms(void) {
    struct timespec ts;
    if (clock_gettime(CLOCK_MONOTONIC, &ts) == 0) {
        return (uint64_t)ts.tv_sec * 1000ULL + (uint64_t)ts.tv_nsec / 1000000ULL;
    }
    return 0;
}

static int check_launch_debounce(const char *key, const char *cmd) {
    const char *rt = getenv("XDG_RUNTIME_DIR");
    if (!rt || !*rt) rt = "/tmp";
    const char *tag = (key && *key) ? key : cmd;
    char safe[128];
    size_t j = 0;
    for (size_t i = 0; tag[i] && j < sizeof(safe) - 1; i++) {
        unsigned char c = (unsigned char)tag[i];
        safe[j++] = (isalnum(c) || c == '-' || c == '_') ? (char)c : '_';
    }
    safe[j] = '\0';

    char path[PATH_MAX];
    snprintf(path, sizeof(path), "%s/rcmd_launch_%s.ts", rt, safe);

    uint64_t now = monotonic_ms();
    int fd = open(path, O_CREAT | O_RDWR | O_CLOEXEC, 0600);
    if (fd < 0) return 0;

    char buf[64];
    ssize_t n = read(fd, buf, sizeof(buf) - 1);
    if (n > 0) {
        buf[n] = '\0';
        uint64_t prev = strtoull(buf, NULL, 10);
        if (now >= prev && (now - prev) < 600ULL) {
            close(fd);
            return 1; /* debounced */
        }
    }

    lseek(fd, 0, SEEK_SET);
    if (ftruncate(fd, 0) == 0) {
        int len = snprintf(buf, sizeof(buf), "%llu\n", (unsigned long long)now);
        if (len > 0) {
            ssize_t w = write(fd, buf, (size_t)len);
            (void)w;
        }
    }
    close(fd);
    return 0;
}

static void launch_detached(const char *key, const char *cmd) {
    if (!cmd || !*cmd) return;
    if (check_launch_debounce(key, cmd)) return;

    release_lock();

    pid_t pid = fork();
    if (pid < 0) return;
    if (pid == 0) {
        setsid();
        pid_t pid2 = fork();
        if (pid2 < 0) _exit(127);
        if (pid2 > 0) _exit(0);

        int devnull = open("/dev/null", O_RDWR);
        if (devnull >= 0) {
            dup2(devnull, STDIN_FILENO);
            dup2(devnull, STDOUT_FILENO);
            dup2(devnull, STDERR_FILENO);
            if (devnull > 2) close(devnull);
        }

        long maxfd = sysconf(_SC_OPEN_MAX);
        if (maxfd < 0 || maxfd > 4096) maxfd = 1024;
        for (int fd = 3; fd < (int)maxfd; fd++) {
            close(fd);
        }

        execl("/bin/bash", "bash", "-c", cmd, (char *)NULL);
        execl("/bin/sh", "sh", "-c", cmd, (char *)NULL);
        _exit(127);
    }
    waitpid(pid, NULL, 0);
}

/* Config lookup */
static int find_config_path(char *out, size_t out_sz) {
    const char *env_cfg = getenv("RCMD_CONFIG");
    if (env_cfg && *env_cfg && access(env_cfg, R_OK) == 0) {
        snprintf(out, out_sz, "%s", env_cfg);
        return 0;
    }

    const char *xdg = getenv("XDG_CONFIG_HOME");
    const char *home = getenv("HOME");
    if (xdg && *xdg) {
        snprintf(out, out_sz, "%s/rcmd/rcmd.conf", xdg);
        if (access(out, R_OK) == 0) return 0;
    } else if (home && *home) {
        snprintf(out, out_sz, "%s/.config/rcmd/rcmd.conf", home);
        if (access(out, R_OK) == 0) return 0;
    }

    if (home && *home) {
        snprintf(out, out_sz, "%s/.config/rcmd.conf", home);
        if (access(out, R_OK) == 0) return 0;
    }

    char exe_path[PATH_MAX];
    ssize_t elen = readlink("/proc/self/exe", exe_path, sizeof(exe_path) - 1);
    if (elen > 0) {
        exe_path[elen] = '\0';
        char *slash = strrchr(exe_path, '/');
        if (slash) {
            *slash = '\0';
            size_t dir_len = strlen(exe_path);
            if (dir_len + sizeof("/rcmd.conf") <= out_sz) {
                memcpy(out, exe_path, dir_len);
                memcpy(out + dir_len, "/rcmd.conf", sizeof("/rcmd.conf"));
                if (access(out, R_OK) == 0) return 0;
            }
        }
    }
    return -1;
}

static int lookup_key_in_config(const char *key, char **cmd_out, char **pat_out, char **mode_out) {
    char cfg_path[PATH_MAX];
    if (find_config_path(cfg_path, sizeof(cfg_path)) != 0) return -1;

    FILE *fp = fopen(cfg_path, "r");
    if (!fp) return -1;

    char line[2048];
    while (fgets(line, sizeof(line), fp)) {
        size_t len = strlen(line);
        while (len > 0 && (line[len - 1] == '\n' || line[len - 1] == '\r')) {
            line[--len] = '\0';
        }
        char *p = trim_inplace(line);
        if (!*p || *p == '#') continue;

        char *fields[4] = { NULL, NULL, NULL, NULL };
        int nf = 0;
        char *cur = p;
        while (nf < 4) {
            char *sep = strchr(cur, '|');
            if (sep) {
                *sep = '\0';
                fields[nf++] = trim_inplace(cur);
                cur = sep + 1;
            } else {
                fields[nf++] = trim_inplace(cur);
                break;
            }
        }
        if (nf >= 2 && strcasecmp(fields[0], key) == 0) {
            const char *c = fields[1] ? fields[1] : "";
            const char *pat = (nf >= 3 && fields[2] && *fields[2]) ? fields[2] : c;
            const char *m = (nf >= 4 && fields[3] && *fields[3]) ? fields[3] : "class";
            *cmd_out = strdup(c);
            *pat_out = strdup(pat);
            *mode_out = strdup(m);
            fclose(fp);
            return 0;
        }
    }
    fclose(fp);
    return -1;
}

/* Dynamic matching helpers */
static void strip_desktop_prefix(const char *in, char *out, size_t out_sz) {
    static const char *prefixes[] = { "gnome-", "xfce4-", "xfce-", "kde-" };
    for (size_t i = 0; i < sizeof(prefixes) / sizeof(prefixes[0]); i++) {
        size_t plen = strlen(prefixes[i]);
        if (strncasecmp(in, prefixes[i], plen) == 0) {
            snprintf(out, out_sz, "%s", in + plen);
            return;
        }
    }
    snprintf(out, out_sz, "%s", in);
}

static void clean_comm_name(const char *in, char *out, size_t out_sz) {
    snprintf(out, out_sz, "%s", in);
    str_to_lower(out);
    static const char *suffixes[] = { "-bin", ".real", "-wrapped" };
    size_t len = strlen(out);
    for (size_t i = 0; i < sizeof(suffixes) / sizeof(suffixes[0]); i++) {
        size_t slen = strlen(suffixes[i]);
        if (len > slen && strcmp(out + len - slen, suffixes[i]) == 0) {
            out[len - slen] = '\0';
            break;
        }
    }
}

static int dynamic_win_matches_key(const ClientWin *cw, const char *key_lower) {
    char comm[256] = "";
    if (cw->pid > 0) {
        char proc_path[64];
        snprintf(proc_path, sizeof(proc_path), "/proc/%lu/comm", cw->pid);
        FILE *fp = fopen(proc_path, "r");
        if (fp) {
            if (fgets(comm, sizeof(comm), fp)) {
                size_t l = strlen(comm);
                while (l > 0 && (comm[l - 1] == '\n' || comm[l - 1] == '\r')) comm[--l] = '\0';
            }
            fclose(fp);
        }
    }

    char comm_l[256], comm_clean[256];
    char inst_clean[256], cls_clean[256];
    clean_comm_name(comm, comm_l, sizeof(comm_l));
    strip_desktop_prefix(comm_l, comm_clean, sizeof(comm_clean));
    strip_desktop_prefix(cw->instance ? cw->instance : "", inst_clean, sizeof(inst_clean));
    strip_desktop_prefix(cw->cls ? cw->cls : "", cls_clean, sizeof(cls_clean));

    const char *base_cands[] = {
        cw->instance, inst_clean, cw->cls, cls_clean, comm_l, comm_clean
    };
    for (size_t i = 0; i < sizeof(base_cands) / sizeof(base_cands[0]); i++) {
        if (base_cands[i] && *base_cands[i] && ci_starts_with(base_cands[i], key_lower)) {
            return 1;
        }
    }

    if (cw->title && *cw->title) {
        const char *last_sep = NULL;
        size_t sep_len = 0;
        const char *p = cw->title;
        while (*p) {
            if (strncmp(p, " \xe2\x80\x94 ", 5) == 0) { /* " — " */
                last_sep = p;
                sep_len = 5;
            } else if (strncmp(p, " - ", 3) == 0) {
                last_sep = p;
                sep_len = 3;
            }
            p++;
        }

        const char *seg = NULL;
        char *dup_seg = NULL;
        if (last_sep) {
            seg = last_sep + sep_len;
        } else {
            const char *t = cw->title;
            if (*t == '(') {
                const char *close = strchr(t, ')');
                if (close && isspace((unsigned char)close[1])) {
                    t = close + 1;
                    while (*t && isspace((unsigned char)*t)) t++;
                }
            }
            seg = t;
        }

        if (seg && *seg) {
            if (ci_starts_with(seg, key_lower)) return 1;
            dup_seg = strdup(seg);
            if (dup_seg) {
                char *saveptr = NULL;
                char *tok = strtok_r(dup_seg, " \t\r\n", &saveptr);
                while (tok) {
                    if (ci_starts_with(tok, key_lower)) {
                        free(dup_seg);
                        return 1;
                    }
                    tok = strtok_r(NULL, " \t\r\n", &saveptr);
                }
                free(dup_seg);
            }
        }
    }
    return 0;
}

/* Desktop matching helper */
static int desktop_matches(unsigned long win_desk, unsigned long target_desk) {
    return win_desk == target_desk || win_desk == STICKY_DESKTOP || target_desk == STICKY_DESKTOP;
}

/* Simulated stacking array helpers */
static int sim_find(const Window *sim, size_t n, Window w) {
    for (size_t i = 0; i < n; i++) {
        if (sim[i] == w) return (int)i;
    }
    return -1;
}

static int sim_is_immediately_above(const Window *sim, size_t n, Window w, Window anchor) {
    int iw = sim_find(sim, n, w);
    int ia = sim_find(sim, n, anchor);
    return (iw >= 0 && ia >= 0 && iw == ia + 1);
}

static void sim_move_after(Window *sim, size_t *n, Window w, Window anchor) {
    int iw = sim_find(sim, *n, w);
    int ia = sim_find(sim, *n, anchor);
    if (ia < 0) return;
    if (iw < 0) {
        /* Insert after ia */
        for (size_t k = *n; k > (size_t)(ia + 1); k--) sim[k] = sim[k - 1];
        sim[ia + 1] = w;
        (*n)++;
        return;
    }
    if (iw == ia + 1) return;
    if (iw < ia) {
        for (int k = iw; k < ia; k++) sim[k] = sim[k + 1];
        sim[ia] = w;
    } else {
        for (int k = iw; k > ia + 1; k--) sim[k] = sim[k - 1];
        sim[ia + 1] = w;
    }
}

/* X11 event helpers */
static Time get_server_timestamp(Display *dpy, Window helper) {
    x11.XSelectInput(dpy, helper, PropertyChangeMask);
    unsigned char dummy = 0;
    x11.XChangeProperty(dpy, helper, atoms[A_WM_NAME], XA_STRING, 8,
                        PropModeAppend, &dummy, 0);
    x11.XFlush(dpy);
    XEvent ev;
    x11.XWindowEvent(dpy, helper, PropertyChangeMask, &ev);
    return ev.xproperty.time;
}

static void send_net_active_window(Display *dpy, Window root, Window target,
                                   Time ts, Window cur_active) {
    XEvent ev;
    memset(&ev, 0, sizeof(ev));
    ev.xclient.type = ClientMessage;
    ev.xclient.window = target;
    ev.xclient.message_type = atoms[A_NET_ACTIVE_WINDOW];
    ev.xclient.format = 32;
    ev.xclient.data.l[0] = 2; /* pager / direct user switcher */
    ev.xclient.data.l[1] = (long)ts;
    ev.xclient.data.l[2] = (long)cur_active;
    ev.xclient.data.l[3] = 0;
    ev.xclient.data.l[4] = 0;
    x11.XSendEvent(dpy, root, False,
                   SubstructureRedirectMask | SubstructureNotifyMask, &ev);
}

static void send_net_current_desktop(Display *dpy, Window root, unsigned long desk, Time ts) {
    XEvent ev;
    memset(&ev, 0, sizeof(ev));
    ev.xclient.type = ClientMessage;
    ev.xclient.window = root;
    ev.xclient.message_type = atoms[A_NET_CURRENT_DESKTOP];
    ev.xclient.format = 32;
    ev.xclient.data.l[0] = (long)desk;
    ev.xclient.data.l[1] = (long)ts;
    x11.XSendEvent(dpy, root, False,
                   SubstructureRedirectMask | SubstructureNotifyMask, &ev);
}

static void restack_above(Display *dpy, Window root, int has_net_restack,
                          Window win, Window anchor) {
    if (win == None || anchor == None || win == anchor) return;
    XEvent ev;
    memset(&ev, 0, sizeof(ev));
    if (has_net_restack) {
        ev.xclient.type = ClientMessage;
        ev.xclient.window = win;
        ev.xclient.message_type = atoms[A_NET_RESTACK_WINDOW];
        ev.xclient.format = 32;
        ev.xclient.data.l[0] = 2; /* pager */
        ev.xclient.data.l[1] = (long)anchor;
        ev.xclient.data.l[2] = Above;
        ev.xclient.data.l[3] = 0;
        ev.xclient.data.l[4] = 0;
        x11.XSendEvent(dpy, root, False,
                       SubstructureRedirectMask | SubstructureNotifyMask, &ev);
    } else {
        /*
         * Synthetic ConfigureRequest bypasses Xorg dix/window.c:2259 BadMatch
         * across reparented WM frames and tells xfwm4 to call clientRaise(win, anchor)
         * without triggering clientActivate / clientSortRing.
         */
        ev.xconfigurerequest.type = ConfigureRequest;
        ev.xconfigurerequest.parent = root;
        ev.xconfigurerequest.window = win;
        ev.xconfigurerequest.above = anchor;
        ev.xconfigurerequest.detail = Above;
        ev.xconfigurerequest.value_mask = CWSibling | CWStackMode;
        x11.XSendEvent(dpy, root, False,
                       SubstructureRedirectMask | SubstructureNotifyMask, &ev);
    }
}

static int run_engine(const char *key_in, const char *cmd,
                      const char *pattern_in, const char *mode_in) {
    char key[64] = "";
    if (key_in) {
        snprintf(key, sizeof(key), "%s", key_in);
        str_to_lower(key);
    }
    const char *pattern = (pattern_in && *pattern_in) ? pattern_in : (cmd ? cmd : "");
    const char *mode = (mode_in && *mode_in) ? mode_in : "class";

    if (load_x11() != 0) {
        if (cmd && *cmd) launch_detached(key, cmd);
        fprintf(stderr, "rcmd: failed to load libX11.so.6\n");
        return 1;
    }

    acquire_lock();

    Display *dpy = x11.XOpenDisplay(NULL);
    if (!dpy) {
        release_lock();
        fprintf(stderr, "rcmd: cannot open X11 display\n");
        return 1;
    }

    x11.XSetErrorHandler(silent_x_error_handler);
    Window root = x11.XDefaultRootWindow(dpy);
    x11.XInternAtoms(dpy, (char **)ATOM_NAMES, ATOM_COUNT, False, atoms);

    /* Query root properties */
    int has_net_restack = 0;
    Atom *sup = NULL;
    unsigned long sup_n = 0;
    if (get_prop_atoms(dpy, root, atoms[A_NET_SUPPORTED], XA_ATOM, &sup, &sup_n) == 0) {
        for (unsigned long i = 0; i < sup_n; i++) {
            if (sup[i] == atoms[A_NET_RESTACK_WINDOW]) {
                has_net_restack = 1;
                break;
            }
        }
        free(sup);
    }

    Window active_win = get_prop_window(dpy, root, atoms[A_NET_ACTIVE_WINDOW]);
    unsigned long cur_desktop = 0;
    if (get_prop_cardinal(dpy, root, atoms[A_NET_CURRENT_DESKTOP], &cur_desktop) != 0) {
        cur_desktop = 0;
    }

    Atom *client_ids = NULL;
    unsigned long client_n = 0;
    if (get_prop_atoms(dpy, root, atoms[A_NET_CLIENT_LIST], XA_WINDOW, &client_ids, &client_n) != 0) {
        client_ids = NULL;
        client_n = 0;
    }

    Atom *stack_ids = NULL;
    unsigned long stack_n = 0;
    if (get_prop_atoms(dpy, root, atoms[A_NET_CLIENT_LIST_STACKING], XA_WINDOW, &stack_ids, &stack_n) != 0) {
        if (client_n > 0) {
            stack_ids = malloc(client_n * sizeof(Atom));
            if (stack_ids) {
                memcpy(stack_ids, client_ids, client_n * sizeof(Atom));
                stack_n = client_n;
            }
        }
    }

    if (client_n == 0) {
        free(stack_ids);
        x11.XCloseDisplay(dpy);
        if (cmd && *cmd) launch_detached(key, cmd);
        release_lock();
        return 0;
    }

    int is_dynamic = (!*pattern && (!cmd || !*cmd));
    ClientWin *clients = calloc(client_n, sizeof(ClientWin));
    if (!clients) {
        free(client_ids);
        free(stack_ids);
        x11.XCloseDisplay(dpy);
        release_lock();
        return 1;
    }

    for (unsigned long i = 0; i < client_n; i++) {
        ClientWin *cw = &clients[i];
        cw->win = (Window)client_ids[i];
        cw->stack_idx = -1;
        for (unsigned long s = 0; s < stack_n; s++) {
            if ((Window)stack_ids[s] == cw->win) {
                cw->stack_idx = (int)s;
                break;
            }
        }

        get_wm_class(dpy, cw->win, &cw->instance, &cw->cls, &cw->instance_class);
        cw->title = get_window_title(dpy, cw->win);
        if (get_prop_cardinal(dpy, cw->win, atoms[A_NET_WM_DESKTOP], &cw->desktop) != 0) {
            cw->desktop = cur_desktop;
        }
        if (is_dynamic) {
            if (get_prop_cardinal(dpy, cw->win, atoms[A_NET_WM_PID], &cw->pid) != 0) {
                cw->pid = 0;
            }
        }

        Atom *wtypes = NULL;
        unsigned long wt_n = 0;
        if (get_prop_atoms(dpy, cw->win, atoms[A_NET_WM_WINDOW_TYPE], XA_ATOM, &wtypes, &wt_n) == 0) {
            for (unsigned long t = 0; t < wt_n; t++) {
                if (wtypes[t] == atoms[A_NET_WM_WINDOW_TYPE_DESKTOP] ||
                    wtypes[t] == atoms[A_NET_WM_WINDOW_TYPE_DOCK] ||
                    wtypes[t] == atoms[A_NET_WM_WINDOW_TYPE_TOOLBAR] ||
                    wtypes[t] == atoms[A_NET_WM_WINDOW_TYPE_MENU] ||
                    wtypes[t] == atoms[A_NET_WM_WINDOW_TYPE_SPLASH]) {
                    cw->is_system = 1;
                    break;
                }
            }
            free(wtypes);
        } else if (cw->desktop == STICKY_DESKTOP && cw->instance_class) {
            if (ci_contains(cw->instance_class, "panel") ||
                ci_contains(cw->instance_class, "desktop") ||
                ci_contains(cw->instance_class, "dock") ||
                ci_contains(cw->instance_class, "tray")) {
                cw->is_system = 1;
            }
        }

        Atom *states = NULL;
        unsigned long st_n = 0;
        if (get_prop_atoms(dpy, cw->win, atoms[A_NET_WM_STATE], XA_ATOM, &states, &st_n) == 0) {
            for (unsigned long s = 0; s < st_n; s++) {
                if (states[s] == atoms[A_NET_WM_STATE_HIDDEN]) cw->state |= STATE_HIDDEN;
                else if (states[s] == atoms[A_NET_WM_STATE_SKIP_TASKBAR]) cw->state |= STATE_SKIP_TASKBAR;
                else if (states[s] == atoms[A_NET_WM_STATE_ABOVE]) cw->state |= STATE_ABOVE;
                else if (states[s] == atoms[A_NET_WM_STATE_BELOW]) cw->state |= STATE_BELOW;
                else if (states[s] == atoms[A_NET_WM_STATE_FULLSCREEN]) cw->state |= STATE_FULLSCREEN;
                else if (states[s] == atoms[A_NET_WM_STATE_SHADED]) cw->state |= STATE_SHADED;
            }
            free(states);
        }

        if (cw->is_system) cw->layer = LAYER_SYSTEM;
        else if (cw->state & STATE_FULLSCREEN) cw->layer = LAYER_FULLSCREEN;
        else if (cw->state & STATE_ABOVE) cw->layer = LAYER_ABOVE;
        else if (cw->state & STATE_BELOW) cw->layer = LAYER_BELOW;
        else cw->layer = LAYER_NORMAL;
    }

    /* Find matching windows in _NET_CLIENT_LIST creation order */
    unsigned long *matched_idx = malloc(client_n * sizeof(unsigned long));
    unsigned long matched_n = 0;

    if (is_dynamic) {
        if (*key) {
            int chosen_client = -1;
            for (int pass = 0; pass < 4 && chosen_client < 0; pass++) {
                int want_hidden = (pass >= 2);
                int want_cur_desk = (pass % 2 == 0);
                for (long s = (long)stack_n - 1; s >= 0; s--) {
                    Window sw = (Window)stack_ids[s];
                    int ci = -1;
                    for (unsigned long i = 0; i < client_n; i++) {
                        if (clients[i].win == sw) {
                            ci = (int)i;
                            break;
                        }
                    }
                    if (ci < 0) continue;
                    ClientWin *cw = &clients[ci];
                    if (cw->is_system || (cw->state & STATE_SKIP_TASKBAR)) continue;
                    int is_hid = (cw->state & STATE_HIDDEN) ? 1 : 0;
                    int on_cur = desktop_matches(cw->desktop, cur_desktop);
                    if (is_hid != want_hidden) continue;
                    if (want_cur_desk && !on_cur) continue;

                    if (dynamic_win_matches_key(cw, key)) {
                        chosen_client = ci;
                        break;
                    }
                }
            }
            if (chosen_client >= 0) {
                const char *target_ic = clients[chosen_client].instance_class;
                for (unsigned long i = 0; i < client_n; i++) {
                    if (clients[i].is_system) continue;
                    if (target_ic && *target_ic && clients[i].instance_class &&
                        strcasecmp(clients[i].instance_class, target_ic) == 0) {
                        matched_idx[matched_n++] = i;
                    }
                }
                if (matched_n == 0) {
                    matched_idx[matched_n++] = (unsigned long)chosen_client;
                }
            }
        }
    } else {
        regex_t re;
        int use_regex = (regcomp(&re, pattern, REG_EXTENDED | REG_ICASE | REG_NOSUB) == 0);
        int by_title = (strcasecmp(mode, "title") == 0);
        for (unsigned long i = 0; i < client_n; i++) {
            if (clients[i].is_system) continue;
            const char *hay = by_title ? clients[i].title : clients[i].instance_class;
            if (!hay) continue;
            int hit = use_regex ? (regexec(&re, hay, 0, NULL, 0) == 0)
                                : ci_contains(hay, pattern);
            if (hit) {
                matched_idx[matched_n++] = i;
            }
        }
        if (use_regex) regfree(&re);
    }

    if (matched_n == 0) {
        for (unsigned long i = 0; i < client_n; i++) {
            free(clients[i].instance);
            free(clients[i].cls);
            free(clients[i].instance_class);
            free(clients[i].title);
        }
        free(clients);
        free(matched_idx);
        free(client_ids);
        free(stack_ids);
        x11.XCloseDisplay(dpy);
        if (!is_dynamic && cmd && *cmd) launch_detached(key, cmd);
        release_lock();
        return 0;
    }

    /* Check if active_win is in matched */
    int active_matched_pos = -1;
    for (unsigned long i = 0; i < matched_n; i++) {
        if (clients[matched_idx[i]].win == active_win) {
            active_matched_pos = (int)i;
            break;
        }
    }

    if (active_matched_pos >= 0) {
        if (matched_n == 1) {
            ClientWin *cw = &clients[matched_idx[0]];
            int on_cur = desktop_matches(cw->desktop, cur_desktop);
            int topmost = 1;
            for (long s = (long)stack_n - 1; s >= 0; s--) {
                Window sw = (Window)stack_ids[s];
                if (sw == cw->win) break;
                for (unsigned long j = 0; j < client_n; j++) {
                    if (clients[j].win == sw) {
                        if (!clients[j].is_system && !(clients[j].state & STATE_HIDDEN) &&
                            desktop_matches(clients[j].desktop, cur_desktop) &&
                            clients[j].layer == cw->layer) {
                            topmost = 0;
                        }
                        break;
                    }
                }
                if (!topmost) break;
            }
            if (!(cw->state & (STATE_HIDDEN | STATE_SHADED)) && on_cur && topmost) {
                /* Already topmost & focused: no-op */
                goto cleanup;
            }
        }

        unsigned long next_pos = (unsigned long)(active_matched_pos + 1) % matched_n;
        ClientWin *target = &clients[matched_idx[next_pos]];
        Window helper = x11.XCreateSimpleWindow(dpy, root, -1, -1, 1, 1, 0, 0, 0);
        Time ts = get_server_timestamp(dpy, helper);
        if (target->desktop != cur_desktop && target->desktop != STICKY_DESKTOP) {
            send_net_current_desktop(dpy, root, target->desktop, ts);
        }
        send_net_active_window(dpy, root, target->win, ts, active_win);
        x11.XSync(dpy, False);
        x11.XDestroyWindow(dpy, helper);
        goto cleanup;
    }

    /* Coming from another app: pick MRU target via 4-tier priority */
    long target_ci = -1;
    for (int pass = 0; pass < 4 && target_ci < 0; pass++) {
        int want_hidden = (pass >= 2);
        int want_cur_desk = (pass % 2 == 0);
        int best_stack = -1;
        for (unsigned long i = 0; i < matched_n; i++) {
            ClientWin *cw = &clients[matched_idx[i]];
            int is_hid = (cw->state & STATE_HIDDEN) ? 1 : 0;
            int on_cur = desktop_matches(cw->desktop, cur_desktop);
            if (is_hid != want_hidden) continue;
            if (want_cur_desk && !on_cur) continue;
            if (cw->stack_idx >= best_stack) {
                best_stack = cw->stack_idx;
                target_ci = (long)matched_idx[i];
            }
        }
    }
    if (target_ci < 0) target_ci = (long)matched_idx[0];

    ClientWin *target = &clients[target_ci];
    unsigned long eff_desk = (target->desktop != STICKY_DESKTOP) ? target->desktop : cur_desktop;

    /* Collect sisters on target's effective desktop, !HIDDEN, LAYER_NORMAL, bottom->top */
    unsigned long *sisters = malloc(matched_n * sizeof(unsigned long));
    unsigned long sisters_n = 0;
    for (unsigned long s = 0; s < stack_n; s++) {
        Window sw = (Window)stack_ids[s];
        if (sw == target->win) continue;
        for (unsigned long i = 0; i < matched_n; i++) {
            unsigned long ci = matched_idx[i];
            if (clients[ci].win == sw) {
                if (!(clients[ci].state & STATE_HIDDEN) &&
                    clients[ci].layer == LAYER_NORMAL &&
                    desktop_matches(clients[ci].desktop, eff_desk)) {
                    sisters[sisters_n++] = ci;
                }
                break;
            }
        }
    }

    int active_is_fs = 0;
    int active_on_eff_desk = 0;
    if (active_win != None) {
        for (unsigned long i = 0; i < client_n; i++) {
            if (clients[i].win == active_win) {
                if (clients[i].state & STATE_FULLSCREEN) active_is_fs = 1;
                if (desktop_matches(clients[i].desktop, eff_desk)) active_on_eff_desk = 1;
                break;
            }
        }
    }

    /* Mutable simulated stacking order for xfwm4 clientRaiseInternal guard */
    size_t sim_cap = stack_n + client_n + 4;
    Window *sim_stack = malloc(sim_cap * sizeof(Window));
    size_t sim_n = stack_n;
    if (sim_n > 0) memcpy(sim_stack, stack_ids, sim_n * sizeof(Window));

    Window helper = x11.XCreateSimpleWindow(dpy, root, -1, -1, 1, 1, 0, 0, 0);
    Time ts = get_server_timestamp(dpy, helper);

    if (target->desktop != cur_desktop && target->desktop != STICKY_DESKTOP) {
        send_net_current_desktop(dpy, root, target->desktop, ts);
    }

    if (!active_is_fs) {
        /* Find highest normal visible non-matched window on eff_desk as anchor */
        Window anchor = None;
        for (long s = (long)stack_n - 1; s >= 0; s--) {
            Window sw = (Window)stack_ids[s];
            int in_matched = 0;
            for (unsigned long i = 0; i < matched_n; i++) {
                if (clients[matched_idx[i]].win == sw) {
                    in_matched = 1;
                    break;
                }
            }
            if (in_matched) continue;
            for (unsigned long i = 0; i < client_n; i++) {
                if (clients[i].win == sw) {
                    if (!clients[i].is_system && !(clients[i].state & STATE_HIDDEN) &&
                        clients[i].layer == LAYER_NORMAL &&
                        desktop_matches(clients[i].desktop, eff_desk)) {
                        anchor = sw;
                    }
                    break;
                }
            }
            if (anchor != None) break;
        }

        if (sisters_n > 0 && anchor != None) {
            for (unsigned long i = 0; i < sisters_n; i++) {
                Window s_win = clients[sisters[i]].win;
                if (s_win != anchor && !sim_is_immediately_above(sim_stack, sim_n, s_win, anchor)) {
                    restack_above(dpy, root, has_net_restack, s_win, anchor);
                    sim_move_after(sim_stack, &sim_n, s_win, anchor);
                }
                anchor = s_win;
            }
        }
        send_net_active_window(dpy, root, target->win, ts, active_win);
    } else {
        /* Fullscreen active window: activate target first to demote fullscreen */
        send_net_active_window(dpy, root, target->win, ts, active_win);

        Window anchor = None;
        if (active_on_eff_desk) {
            anchor = active_win;
        } else {
            for (long s = (long)stack_n - 1; s >= 0; s--) {
                Window sw = (Window)stack_ids[s];
                int in_matched = 0;
                for (unsigned long i = 0; i < matched_n; i++) {
                    if (clients[matched_idx[i]].win == sw) {
                        in_matched = 1;
                        break;
                    }
                }
                if (in_matched) continue;
                for (unsigned long i = 0; i < client_n; i++) {
                    if (clients[i].win == sw) {
                        if (!clients[i].is_system && !(clients[i].state & STATE_HIDDEN) &&
                            clients[i].layer == LAYER_NORMAL &&
                            desktop_matches(clients[i].desktop, eff_desk)) {
                            anchor = sw;
                        }
                        break;
                    }
                }
                if (anchor != None) break;
            }
        }

        if (sisters_n > 0 && anchor != None) {
            /* Update sim_stack to reflect active_win demoted & target raised above it */
            if (active_on_eff_desk) {
                Window top_norm = None;
                for (long s = (long)sim_n - 1; s >= 0; s--) {
                    Window sw = sim_stack[s];
                    for (unsigned long i = 0; i < client_n; i++) {
                        if (clients[i].win == sw && clients[i].layer == LAYER_NORMAL) {
                            top_norm = sw;
                            break;
                        }
                    }
                    if (top_norm != None) break;
                }
                if (top_norm != None && top_norm != active_win) {
                    sim_move_after(sim_stack, &sim_n, active_win, top_norm);
                }
                sim_move_after(sim_stack, &sim_n, target->win, active_win);
            }
            for (unsigned long i = 0; i < sisters_n; i++) {
                Window s_win = clients[sisters[i]].win;
                if (s_win != anchor && !sim_is_immediately_above(sim_stack, sim_n, s_win, anchor)) {
                    restack_above(dpy, root, has_net_restack, s_win, anchor);
                    sim_move_after(sim_stack, &sim_n, s_win, anchor);
                }
                anchor = s_win;
            }
            /* Re-assert target at top so WM last_raise == target (focus is already target) */
            send_net_active_window(dpy, root, target->win, ts, active_win);
        }
    }

    x11.XSync(dpy, False);
    x11.XDestroyWindow(dpy, helper);
    free(sim_stack);
    free(sisters);

cleanup:
    for (unsigned long i = 0; i < client_n; i++) {
        free(clients[i].instance);
        free(clients[i].cls);
        free(clients[i].instance_class);
        free(clients[i].title);
    }
    free(clients);
    free(matched_idx);
    free(client_ids);
    free(stack_ids);
    x11.XCloseDisplay(dpy);
    release_lock();
    return 0;
}

int main(int argc, char **argv) {
    if (argc >= 2 && strcmp(argv[1], "--run") == 0) {
        const char *key = (argc > 2) ? argv[2] : "";
        const char *cmd = (argc > 3) ? argv[3] : "";
        const char *pat = (argc > 4) ? argv[4] : "";
        const char *mode = (argc > 5) ? argv[5] : "class";
        return run_engine(key, cmd, pat, mode);
    }

    if (argc >= 3 && strcmp(argv[1], "--dispatch") == 0) {
        if (argc >= 4) {
            const char *direct_cmd = argv[2];
            const char *direct_pat = argv[3];
            const char *direct_mode = (argc >= 5) ? argv[4] : "class";
            return run_engine("", direct_cmd, direct_pat, direct_mode);
        }
        const char *input = argv[2];
        char *cmd = NULL, *pat = NULL, *mode = NULL;
        if (lookup_key_in_config(input, &cmd, &pat, &mode) == 0) {
            int rc = run_engine(input, cmd, pat, mode);
            free(cmd);
            free(pat);
            free(mode);
            return rc;
        }
        if (strlen(input) == 1) {
            return run_engine(input, "", "", "class");
        }
        return run_engine("", input, input, "class");
    }

    fprintf(stderr, "Usage: %s --dispatch <arg1> [arg2] [arg3] | --run <key> <cmd> <pat> <mode>\n",
            argv[0]);
    return 2;
}
