/* SPDX-License-Identifier: MPL-2.0 */
/* libvinput-udev — libudev interposer for libvirtualinput (P2).
 *
 * Preloaded alongside libvinput-preload.so.  Virtual input devices are
 * appended to what the real libudev reports; every other object, subsystem
 * and filter is forwarded to the real library.  The real library is reached
 * with dlsym(RTLD_NEXT, ...), so no SONAME replacement is needed.
 */
#define _GNU_SOURCE
#include <dlfcn.h>
#include <errno.h>
#include <fcntl.h>
#include <libudev.h>
#include <linux/input.h>
#include <poll.h>
#include <pthread.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/auxv.h>
#include <sys/epoll.h>
#include <sys/eventfd.h>
#include <sys/socket.h>
#include <sys/sysmacros.h>
#include <unistd.h>

#include "json.h"
#include "vi_proto.h"

#define VI_MAGIC 0x564c4956u
#define MAX_DEVS 64

struct vi_list {
    uint32_t magic;
    char *name;
    char *value;
    struct vi_list *next;
};

struct vi_udev {
    uint32_t magic;
    int ref;
    void *real;
};

struct vi_enum {
    uint32_t magic;
    int ref;
    void *real;
    struct vi_list *match_subsystems;
    struct vi_list *list;
};

struct vi_dev {
    uint32_t magic;
    int ref;
    void *real;
    char *syspath;
    char *devnode;
    char *sysname;
    char *subsystem;
    char *devtype;
    char *driver;
    char *action;
    char *devpath;
    dev_t devnum;
    unsigned long long seq;
    int initialized;
    struct vi_list *props;
    /* P16b hidraw: synthesized HID parent (lazily created, owned by this
     * device) and the uevent string served for the parent's "uevent"
     * sysattr. uevent_str is owned by the hidraw device itself. */
    struct vi_dev *parent;
    char *parent_sysname;
    char *uevent_str;
};

struct vi_monitor {
    uint32_t magic;
    int ref;
    void *real;
    int epfd;
    int watch_fd;
    int control_fd;
    uint32_t next_id;
    struct vi_list *match_subsystems;
    char *match_devtype;
    int real_monitor; /* broker unavailable: delegate the monitor to real libudev */
};

static int g_ready;
static int g_mode; /* 0 = off (full passthrough), 1 = virtual */
static void *g_real_handle; /* real libudev handle when RTLD_NEXT is unavailable */
static pthread_once_t g_once = PTHREAD_ONCE_INIT;
static void *(*real_new)(void);
static void *(*real_ref)(void *);
static void *(*real_unref)(void *);
static void *(*real_enum_new)(void *);
static void *(*real_enum_ref)(void *);
static void *(*real_enum_unref)(void *);
static int (*real_enum_add_match_subsystem)(void *, const char *);
static int (*real_enum_add_match_sysname)(void *, const char *);
static int (*real_enum_add_match_property)(void *, const char *, const char *);
static int (*real_enum_scan)(void *);
static void *(*real_enum_list)(void *);
static void *(*real_list_next)(void *);
static const char *(*real_list_name)(void *);
static const char *(*real_list_value)(void *);
static void *(*real_dev_new_syspath)(void *, const char *);
static void *(*real_dev_new_devnum)(void *, char, dev_t);
static void *(*real_dev_new_subsys)(void *, const char *, const char *);
static void *(*real_dev_ref)(void *);
static void *(*real_dev_unref)(void *);
static const char *(*real_dev_get)(void *, const char *);
static const char *(*real_dev_sysattr_value)(void *, const char *);
static void *(*real_dev_get_parent_ss)(void *, const char *, const char *);
static const char *(*real_dev_syspath)(void *);
static const char *(*real_dev_devnode)(void *);
static const char *(*real_dev_sysname)(void *);
static const char *(*real_dev_subsystem)(void *);
static const char *(*real_dev_devtype)(void *);
static const char *(*real_dev_driver)(void *);
static const char *(*real_dev_action)(void *);
static const char *(*real_dev_devpath)(void *);
static dev_t (*real_dev_devnum)(void *);
static int (*real_dev_isinit)(void *);
static unsigned long long (*real_dev_seqnum)(void *);
static void *(*real_dev_props)(void *);
static void *(*real_dev_sysattrs)(void *);
static void *(*real_dev_devlinks)(void *);
static void *(*real_dev_get_parent)(void *);
static void *(*real_list_by_name)(void *, const char *);
static void *(*real_mon_ref)(void *);
static void *(*real_mon_unref)(void *);
static void *(*real_mon_new)(void *, const char *);
static int (*real_mon_enable)(void *);
static int (*real_mon_getfd)(void *);
static void *(*real_mon_recv)(void *);
static int (*real_mon_filter)(void *, const char *, const char *);

/* Resolve every real udev symbol.  When `h` is non-NULL the real libudev was
 * dlopen()ed by us (RTLD_NEXT unavailable, e.g. the shim is the only libudev in
 * the process); otherwise the real library is reached through RTLD_NEXT.  A
 * per-symbol fallback to RTLD_NEXT keeps mixed setups working. */
static void resolve_all(void *h) {
    real_new = h ? (void *)dlsym(h, "udev_new") : NULL;
    if (!real_new) real_new = (void *)dlsym(RTLD_NEXT, "udev_new");
    real_ref = h ? (void *)dlsym(h, "udev_ref") : NULL;
    if (!real_ref) real_ref = (void *)dlsym(RTLD_NEXT, "udev_ref");
    real_unref = h ? (void *)dlsym(h, "udev_unref") : NULL;
    if (!real_unref) real_unref = (void *)dlsym(RTLD_NEXT, "udev_unref");
    real_enum_new = h ? (void *)dlsym(h, "udev_enumerate_new") : NULL;
    if (!real_enum_new) real_enum_new = (void *)dlsym(RTLD_NEXT, "udev_enumerate_new");
    real_enum_ref = h ? (void *)dlsym(h, "udev_enumerate_ref") : NULL;
    if (!real_enum_ref) real_enum_ref = (void *)dlsym(RTLD_NEXT, "udev_enumerate_ref");
    real_enum_unref = h ? (void *)dlsym(h, "udev_enumerate_unref") : NULL;
    if (!real_enum_unref) real_enum_unref = (void *)dlsym(RTLD_NEXT, "udev_enumerate_unref");
    real_enum_add_match_subsystem = h ? (void *)dlsym(h, "udev_enumerate_add_match_subsystem") : NULL;
    if (!real_enum_add_match_subsystem) real_enum_add_match_subsystem = (void *)dlsym(RTLD_NEXT, "udev_enumerate_add_match_subsystem");
    real_enum_add_match_sysname = h ? (void *)dlsym(h, "udev_enumerate_add_match_sysname") : NULL;
    if (!real_enum_add_match_sysname) real_enum_add_match_sysname = (void *)dlsym(RTLD_NEXT, "udev_enumerate_add_match_sysname");
    real_enum_add_match_property = h ? (void *)dlsym(h, "udev_enumerate_add_match_property") : NULL;
    if (!real_enum_add_match_property) real_enum_add_match_property = (void *)dlsym(RTLD_NEXT, "udev_enumerate_add_match_property");
    real_enum_scan = h ? (void *)dlsym(h, "udev_enumerate_scan_devices") : NULL;
    if (!real_enum_scan) real_enum_scan = (void *)dlsym(RTLD_NEXT, "udev_enumerate_scan_devices");
    real_enum_list = h ? (void *)dlsym(h, "udev_enumerate_get_list_entry") : NULL;
    if (!real_enum_list) real_enum_list = (void *)dlsym(RTLD_NEXT, "udev_enumerate_get_list_entry");
    real_list_next = h ? (void *)dlsym(h, "udev_list_entry_get_next") : NULL;
    if (!real_list_next) real_list_next = (void *)dlsym(RTLD_NEXT, "udev_list_entry_get_next");
    real_list_name = h ? (void *)dlsym(h, "udev_list_entry_get_name") : NULL;
    if (!real_list_name) real_list_name = (void *)dlsym(RTLD_NEXT, "udev_list_entry_get_name");
    real_list_value = h ? (void *)dlsym(h, "udev_list_entry_get_value") : NULL;
    if (!real_list_value) real_list_value = (void *)dlsym(RTLD_NEXT, "udev_list_entry_get_value");
    real_dev_new_syspath = h ? (void *)dlsym(h, "udev_device_new_from_syspath") : NULL;
    if (!real_dev_new_syspath) real_dev_new_syspath = (void *)dlsym(RTLD_NEXT, "udev_device_new_from_syspath");
    real_dev_new_devnum = h ? (void *)dlsym(h, "udev_device_new_from_devnum") : NULL;
    if (!real_dev_new_devnum) real_dev_new_devnum = (void *)dlsym(RTLD_NEXT, "udev_device_new_from_devnum");
    real_dev_new_subsys = h ? (void *)dlsym(h, "udev_device_new_from_subsystem_sysname") : NULL;
    if (!real_dev_new_subsys) real_dev_new_subsys = (void *)dlsym(RTLD_NEXT, "udev_device_new_from_subsystem_sysname");
    real_dev_ref = h ? (void *)dlsym(h, "udev_device_ref") : NULL;
    if (!real_dev_ref) real_dev_ref = (void *)dlsym(RTLD_NEXT, "udev_device_ref");
    real_dev_unref = h ? (void *)dlsym(h, "udev_device_unref") : NULL;
    if (!real_dev_unref) real_dev_unref = (void *)dlsym(RTLD_NEXT, "udev_device_unref");
    real_dev_get = h ? (void *)dlsym(h, "udev_device_get_property_value") : NULL;
    if (!real_dev_get) real_dev_get = (void *)dlsym(RTLD_NEXT, "udev_device_get_property_value");
    real_dev_sysattr_value = h ? (void *)dlsym(h, "udev_device_get_sysattr_value") : NULL;
    if (!real_dev_sysattr_value) real_dev_sysattr_value = (void *)dlsym(RTLD_NEXT, "udev_device_get_sysattr_value");
    real_dev_get_parent_ss = h ? (void *)dlsym(h, "udev_device_get_parent_with_subsystem_devtype") : NULL;
    if (!real_dev_get_parent_ss) real_dev_get_parent_ss = (void *)dlsym(RTLD_NEXT, "udev_device_get_parent_with_subsystem_devtype");
    real_dev_syspath = h ? (void *)dlsym(h, "udev_device_get_syspath") : NULL;
    if (!real_dev_syspath) real_dev_syspath = (void *)dlsym(RTLD_NEXT, "udev_device_get_syspath");
    real_dev_devnode = h ? (void *)dlsym(h, "udev_device_get_devnode") : NULL;
    if (!real_dev_devnode) real_dev_devnode = (void *)dlsym(RTLD_NEXT, "udev_device_get_devnode");
    real_dev_sysname = h ? (void *)dlsym(h, "udev_device_get_sysname") : NULL;
    if (!real_dev_sysname) real_dev_sysname = (void *)dlsym(RTLD_NEXT, "udev_device_get_sysname");
    real_dev_subsystem = h ? (void *)dlsym(h, "udev_device_get_subsystem") : NULL;
    if (!real_dev_subsystem) real_dev_subsystem = (void *)dlsym(RTLD_NEXT, "udev_device_get_subsystem");
    real_dev_devtype = h ? (void *)dlsym(h, "udev_device_get_devtype") : NULL;
    if (!real_dev_devtype) real_dev_devtype = (void *)dlsym(RTLD_NEXT, "udev_device_get_devtype");
    real_dev_driver = h ? (void *)dlsym(h, "udev_device_get_driver") : NULL;
    if (!real_dev_driver) real_dev_driver = (void *)dlsym(RTLD_NEXT, "udev_device_get_driver");
    real_dev_action = h ? (void *)dlsym(h, "udev_device_get_action") : NULL;
    if (!real_dev_action) real_dev_action = (void *)dlsym(RTLD_NEXT, "udev_device_get_action");
    real_dev_devpath = h ? (void *)dlsym(h, "udev_device_get_devpath") : NULL;
    if (!real_dev_devpath) real_dev_devpath = (void *)dlsym(RTLD_NEXT, "udev_device_get_devpath");
    real_dev_devnum = h ? (void *)dlsym(h, "udev_device_get_devnum") : NULL;
    if (!real_dev_devnum) real_dev_devnum = (void *)dlsym(RTLD_NEXT, "udev_device_get_devnum");
    real_dev_isinit = h ? (void *)dlsym(h, "udev_device_get_is_initialized") : NULL;
    if (!real_dev_isinit) real_dev_isinit = (void *)dlsym(RTLD_NEXT, "udev_device_get_is_initialized");
    real_dev_seqnum = h ? (void *)dlsym(h, "udev_device_get_seqnum") : NULL;
    if (!real_dev_seqnum) real_dev_seqnum = (void *)dlsym(RTLD_NEXT, "udev_device_get_seqnum");
    real_dev_props = h ? (void *)dlsym(h, "udev_device_get_properties_list_entry") : NULL;
    if (!real_dev_props) real_dev_props = (void *)dlsym(RTLD_NEXT, "udev_device_get_properties_list_entry");
    real_dev_sysattrs = h ? (void *)dlsym(h, "udev_device_get_sysattr_list_entry") : NULL;
    if (!real_dev_sysattrs) real_dev_sysattrs = (void *)dlsym(RTLD_NEXT, "udev_device_get_sysattr_list_entry");
    real_dev_devlinks = h ? (void *)dlsym(h, "udev_device_get_devlinks_list_entry") : NULL;
    if (!real_dev_devlinks) real_dev_devlinks = (void *)dlsym(RTLD_NEXT, "udev_device_get_devlinks_list_entry");
    real_dev_get_parent = h ? (void *)dlsym(h, "udev_device_get_parent") : NULL;
    if (!real_dev_get_parent) real_dev_get_parent = (void *)dlsym(RTLD_NEXT, "udev_device_get_parent");
    real_list_by_name = h ? (void *)dlsym(h, "udev_list_entry_get_by_name") : NULL;
    if (!real_list_by_name) real_list_by_name = (void *)dlsym(RTLD_NEXT, "udev_list_entry_get_by_name");
    real_mon_ref = h ? (void *)dlsym(h, "udev_monitor_ref") : NULL;
    if (!real_mon_ref) real_mon_ref = (void *)dlsym(RTLD_NEXT, "udev_monitor_ref");
    real_mon_unref = h ? (void *)dlsym(h, "udev_monitor_unref") : NULL;
    if (!real_mon_unref) real_mon_unref = (void *)dlsym(RTLD_NEXT, "udev_monitor_unref");
    real_mon_new = h ? (void *)dlsym(h, "udev_monitor_new_from_netlink") : NULL;
    if (!real_mon_new) real_mon_new = (void *)dlsym(RTLD_NEXT, "udev_monitor_new_from_netlink");
    real_mon_enable = h ? (void *)dlsym(h, "udev_monitor_enable_receiving") : NULL;
    if (!real_mon_enable) real_mon_enable = (void *)dlsym(RTLD_NEXT, "udev_monitor_enable_receiving");
    real_mon_getfd = h ? (void *)dlsym(h, "udev_monitor_get_fd") : NULL;
    if (!real_mon_getfd) real_mon_getfd = (void *)dlsym(RTLD_NEXT, "udev_monitor_get_fd");
    real_mon_recv = h ? (void *)dlsym(h, "udev_monitor_receive_device") : NULL;
    if (!real_mon_recv) real_mon_recv = (void *)dlsym(RTLD_NEXT, "udev_monitor_receive_device");
    real_mon_filter = h ? (void *)dlsym(h, "udev_monitor_filter_add_match_subsystem_devtype") : NULL;
    if (!real_mon_filter) real_mon_filter = (void *)dlsym(RTLD_NEXT, "udev_monitor_filter_add_match_subsystem_devtype");
}

/* Virtual mode is opt-in (VINPUT_MODE=virtual) and is force-disabled for
 * secure-exec (AT_SECURE) so setuid binaries never get virtual objects.  Every
 * other value (unset / "off" / unknown) is a full passthrough to the real
 * libudev — this is what keeps PID 1 and ordinary processes untouched. */
static int detect_mode(void) {
    if (getauxval(AT_SECURE)) return 0;
    const char *m = getenv("VINPUT_MODE");
    if (m && strcmp(m, "virtual") == 0) return 1;
    return 0;
}

static void init_state(void) {
    /* Resolve the real libudev through its own handle.  dlopen() returns the
     * already-loaded real library (udevscan, libinput, ... link it) or loads it
     * on demand; dlsym(handle, ...) reliably yields the real symbols.
     *
     * RTLD_NEXT is deliberately NOT relied upon: when the shim is preloaded,
     * dlsym(RTLD_NEXT, ...) issued from the shim does not reliably reach the
     * real libudev in the global scope.  A minimal reproduction (a preloaded
     * lib calling dlsym(RTLD_NEXT, "udev_new"/"udev_ref"/...) returns NULL for
     * every symbol; in the shim only the very first lookup succeeded).  The
     * dlopen handle avoids this entirely; RTLD_NEXT remains only a last-resort
     * fallback.  The shim has its own SONAME (libvinput-udev.so), so dlopen
     * never resolves to the shim itself. */
    g_real_handle = dlopen("libudev.so.1", RTLD_NOW | RTLD_LOCAL);
    resolve_all(g_real_handle);
    g_mode = detect_mode();
    g_ready = 1;
}

static void ensure_init(void) {
    pthread_once(&g_once, init_state);
}

static bool is_magic(const void *p, uint32_t magic) {
    return p && *(const uint32_t *)p == magic;
}

static char *xstrdup(const char *s) {
    return s ? strdup(s) : NULL;
}

static void list_free(struct vi_list *l) {
    while (l) {
        struct vi_list *n = l->next;
        free(l->name);
        free(l->value);
        free(l);
        l = n;
    }
}

static void list_add(struct vi_list **head, const char *name, const char *value) {
    struct vi_list *n = (struct vi_list *)calloc(1, sizeof(*n));
    if (!n) return;
    n->magic = VI_MAGIC;
    n->name = xstrdup(name);
    n->value = xstrdup(value);
    if (!*head) {
        *head = n;
        return;
    }
    struct vi_list *p = *head;
    while (p->next) p = p->next;
    p->next = n;
}

static const char *socket_path(void) {
    static char buf[4096];
    const char *e = getenv("VINPUT_SOCKET");
    if (e && *e) return e;
    const char *rt = getenv("XDG_RUNTIME_DIR");
    if (!rt || !*rt) return NULL;
    snprintf(buf, sizeof(buf), "%s/libvirtualinput/control.sock", rt);
    return buf;
}

/* True if `subsystem` passes the accumulated match filter.  An empty/NULL
 * filter matches everything (real udev semantics: a device matches if its
 * subsystem equals any added match). */
static bool match_subsystem_passes(struct vi_list *subs, const char *subsystem) {
    if (!subs) return true;
    for (struct vi_list *p = subs; p; p = p->next)
        if (p->name && strcmp(p->name, subsystem) == 0) return true;
    return false;
}

static bool list_has_name(struct vi_list *subs, const char *name) {
    for (struct vi_list *p = subs; p; p = p->next)
        if (p->name && strcmp(p->name, name) == 0) return true;
    return false;
}

/* ---- capability-based classification (systemd input_id semantics) ---- */

static bool arr_has_code(const json_value *a, unsigned long long code) {
    if (!a || a->t != J_ARR) return false;
    for (size_t i = 0; i < a->n_items; i++) {
        int ok = 0;
        long long v = json_as_num(a->items[i], &ok);
        if (ok && (unsigned long long)v == code) return true;
    }
    return false;
}

/* abs[] entries are objects with a "code" field. */
static bool arr_has_abs_code(const json_value *a, unsigned long long code) {
    if (!a || a->t != J_ARR) return false;
    for (size_t i = 0; i < a->n_items; i++) {
        int ok = 0;
        long long v = json_as_num(json_obj_get(a->items[i], "code"), &ok);
        if (ok && (unsigned long long)v == code) return true;
    }
    return false;
}

/* Set ID_INPUT_* properties from the device's advertised capabilities.
 * Name- and event-number-independent; does not use FF support as the sole
 * gamepad signal (vibration-less pads still classify as joysticks). */
static void classify_input(const json_value *d, struct vi_list **props) {
    const json_value *keys = json_obj_get(d, "keys");
    const json_value *abs = json_obj_get(d, "abs");
    const json_value *rel = json_obj_get(d, "rel");
    const json_value *prop = json_obj_get(d, "props");

    bool direct = arr_has_code(prop, INPUT_PROP_DIRECT);
    bool pointer = arr_has_code(prop, INPUT_PROP_POINTER);
    bool accel = arr_has_code(prop, INPUT_PROP_ACCELEROMETER);
    bool mt_x = arr_has_abs_code(abs, ABS_MT_POSITION_X);
    bool mt_y = arr_has_abs_code(abs, ABS_MT_POSITION_Y);
    bool touch = arr_has_code(keys, BTN_TOUCH);
    bool tool_pen = arr_has_code(keys, BTN_TOOL_PEN);
    bool tool_finger = arr_has_code(keys, BTN_TOOL_FINGER);
    bool gamepad = arr_has_code(keys, BTN_GAMEPAD) || arr_has_code(keys, BTN_JOYSTICK);
    bool mouse = arr_has_code(keys, BTN_MOUSE) ||
                 (arr_has_code(rel, REL_X) && arr_has_code(rel, REL_Y) && arr_has_code(keys, BTN_LEFT));
    bool keyboard = arr_has_code(keys, KEY_A) || arr_has_code(keys, KEY_1) || arr_has_code(keys, KEY_ESC);
    bool any_key = keys && keys->t == J_ARR && keys->n_items > 0;

    if (direct && (mt_x || mt_y || touch))
        list_add(props, "ID_INPUT_TOUCHSCREEN", "1");
    if (pointer && (tool_pen || tool_finger || mt_x)) {
        if (tool_pen) list_add(props, "ID_INPUT_TABLET", "1");
        else list_add(props, "ID_INPUT_TOUCHPAD", "1");
    }
    if (gamepad)
        list_add(props, "ID_INPUT_JOYSTICK", "1");
    if (accel)
        list_add(props, "ID_INPUT_ACCELEROMETER", "1");
    if (keyboard) {
        list_add(props, "ID_INPUT_KEYBOARD", "1");
        list_add(props, "ID_INPUT_KEY", "1");
    } else if (any_key) {
        list_add(props, "ID_INPUT_KEY", "1");
    }
    if (mouse)
        list_add(props, "ID_INPUT_MOUSE", "1");
}

/* Fetch the daemon's device list.  Returns a chain of synthetic sysnames. */
static struct vi_list *virtual_devices(struct vi_list *match_subsystems) {
    struct vi_list *out = NULL;
    const char *path = socket_path();
    if (!path) return NULL;
    int fd = -1;
    if (vi_proto_connect(path, 1000, "admin", &fd) != 0) return NULL;
    json_value *reply = NULL;
    uint32_t id = 1;
    if (vi_proto_rpc(fd, &id, "{\"v\":1,\"id\":0,\"op\":\"list\"}", &reply, NULL) != 0) {
        close(fd);
        return NULL;
    }
    const json_value *devices = json_obj_get(json_obj_get(reply, "result"), "devices");
    if (devices && devices->t == J_ARR) {
        for (size_t i = 0; i < devices->n_items; i++) {
            const json_value *d = devices->items[i];
            const json_value *sub = json_obj_get(d, "subsystem");
            const char *subsystem = sub && sub->t == J_STR ? sub->s : "input";
            if (match_subsystem_passes(match_subsystems, subsystem)) {
                const json_value *sysname = json_obj_get(d, "input_sysname");
                const char *name = sysname && sysname->t == J_STR ? sysname->s : NULL;
                if (name) {
                    char syspath[256];
                    snprintf(syspath, sizeof(syspath), "/sys/devices/virtual/input/%s", name);
                    /* Real udev uses the syspath as the list-entry *name* (SDL relies on
                     * this); udevscan reads the *value*.  Provide the syspath for both. */
                    list_add(&out, syspath, syspath);
                }
            }
            /* P16b: hidraw enumeration for SDL HIDAPI (subsystem "hidraw"). */
            if (getenv("VINPUT_DEBUG_UDEV")) fprintf(stderr, "[vdbg-udev] desc hidraw_node=%s match=%d\n",
                json_obj_get(d, "hidraw_node") && json_obj_get(d, "hidraw_node")->t == J_STR ? json_obj_get(d, "hidraw_node")->s : "(null)",
                match_subsystem_passes(match_subsystems, "hidraw"));
            if (match_subsystem_passes(match_subsystems, "hidraw")) {
                const json_value *hsys = json_obj_get(d, "hidraw_sysname");
                const json_value *hpar = json_obj_get(d, "hid_sysname");
                const char *hsn = hsys && hsys->t == J_STR ? hsys->s : NULL;
                const char *hpn = hpar && hpar->t == J_STR ? hpar->s : NULL;
                if (hsn && hpn) {
                    char syspath[512];
                    snprintf(syspath, sizeof(syspath), "/sys/devices/virtual/misc/uhid/%s/hidraw/%s", hpn, hsn);
                    list_add(&out, syspath, syspath);
                }
            }
        }
    }
    json_free(reply);
    close(fd);
    return out;
}

static struct vi_dev *dev_from_desc(const json_value *d, const char *action) {
    struct vi_dev *v = (struct vi_dev *)calloc(1, sizeof(*v));
    if (!v) return NULL;
    v->magic = VI_MAGIC;
    v->ref = 1;
    v->subsystem = xstrdup("input");
    v->initialized = 1;
    v->action = xstrdup(action ? action : "add");
    const json_value *x;
    int ok = 0;
    x = json_obj_get(d, "name");
    char name[80] = {0};
    if (x && x->t == J_STR) snprintf(name, sizeof(name), "%s", x->s);
    x = json_obj_get(d, "input_sysname");
    const char *sysname = x && x->t == J_STR ? x->s : "input1000";
    v->sysname = xstrdup(sysname);
    v->syspath = malloc(256);
    snprintf(v->syspath, 256, "/sys/devices/virtual/input/%s", sysname);
    v->devpath = xstrdup(v->syspath);
    x = json_obj_get(d, "event_node");
    v->devnode = xstrdup(x && x->t == J_STR ? x->s : NULL);
    x = json_obj_get(d, "event_devnum");
    dev_t devnum = makedev(13, 1000);
    if (x) {
        devnum = makedev((unsigned)json_as_num(json_obj_get(x, "major"), &ok),
                         (unsigned)json_as_num(json_obj_get(x, "minor"), &ok));
    }
    v->devnum = devnum;
    char buf[64];
    snprintf(buf, sizeof(buf), "%u", major(devnum));
    list_add(&v->props, "MAJOR", buf);
    snprintf(buf, sizeof(buf), "%u", minor(devnum));
    list_add(&v->props, "MINOR", buf);
    list_add(&v->props, "DEVNAME", v->devnode ? v->devnode : "");
    list_add(&v->props, "DEVPATH", v->syspath);
    list_add(&v->props, "ID_INPUT", "1");
    classify_input(d, &v->props); /* ID_INPUT_JOYSTICK/KEYBOARD/MOUSE/TOUCHSCREEN/... */
    x = json_obj_get(d, "vendor");
    snprintf(buf, sizeof(buf), "%04x", (unsigned)json_as_num(x, &ok));
    list_add(&v->props, "ID_VENDOR_ID", buf);
    x = json_obj_get(d, "product");
    snprintf(buf, sizeof(buf), "%04x", (unsigned)json_as_num(x, &ok));
    list_add(&v->props, "ID_MODEL_ID", buf);
    (void)name;
    return v;
}

static json_value *fetch_list_reply(void);

/* Build a hidraw vi_dev from a broker descriptor that carries hidraw
 * fields. The HID parent uevent string is synthesized here (kernel format)
 * and served through udev_device_get_sysattr_value(parent, "uevent"). */
static struct vi_dev *dev_from_desc_hidraw(const json_value *d, const char *action) {
    const json_value *x;
    int ok = 0;
    x = json_obj_get(d, "hidraw_node");
    if (!x || x->t != J_STR) return NULL;
    struct vi_dev *v = (struct vi_dev *)calloc(1, sizeof(*v));
    if (!v) return NULL;
    v->magic = VI_MAGIC;
    v->ref = 1;
    v->subsystem = xstrdup("hidraw");
    v->initialized = 1;
    v->action = xstrdup(action ? action : "add");
    x = json_obj_get(d, "hidraw_sysname");
    v->sysname = xstrdup(x && x->t == J_STR ? x->s : "hidraw1000");
    x = json_obj_get(d, "hid_sysname");
    v->parent_sysname = xstrdup(x && x->t == J_STR ? x->s : "0005:0000:0000.0000");
    v->syspath = malloc(512);
    snprintf(v->syspath, 512, "/sys/devices/virtual/misc/uhid/%s/hidraw/%s",
             v->parent_sysname, v->sysname);
    v->devpath = xstrdup(v->syspath);
    x = json_obj_get(d, "hidraw_node");
    v->devnode = xstrdup(x && x->t == J_STR ? x->s : NULL);
    x = json_obj_get(d, "hidraw_devnum");
    dev_t devnum = makedev(511, 1000);
    if (x) {
        devnum = makedev((unsigned)json_as_num(json_obj_get(x, "major"), &ok),
                         (unsigned)json_as_num(json_obj_get(x, "minor"), &ok));
    }
    v->devnum = devnum;
    char buf[64];
    snprintf(buf, sizeof(buf), "%u", major(devnum));
    list_add(&v->props, "MAJOR", buf);
    snprintf(buf, sizeof(buf), "%u", minor(devnum));
    list_add(&v->props, "MINOR", buf);
    list_add(&v->props, "DEVNAME", v->devnode ? v->devnode : "");
    list_add(&v->props, "DEVPATH", v->syspath);
    /* Synthesized HID parent uevent (kernel hid uevent format). */
    {
        char nbuf[80] = "", pbuf[128] = "", ubuf[128] = "";
        x = json_obj_get(d, "name");
        if (x && x->t == J_STR) snprintf(nbuf, sizeof(nbuf), "%s", x->s);
        x = json_obj_get(d, "phys");
        if (x && x->t == J_STR) snprintf(pbuf, sizeof(pbuf), "%s", x->s);
        x = json_obj_get(d, "uniq");
        if (x && x->t == J_STR) snprintf(ubuf, sizeof(ubuf), "%s", x->s);
        unsigned bus = (unsigned)json_as_num(json_obj_get(d, "bustype"), &ok);
        unsigned vid = (unsigned)json_as_num(json_obj_get(d, "vendor"), &ok);
        unsigned pid = (unsigned)json_as_num(json_obj_get(d, "product"), &ok);
        v->uevent_str = malloc(1024);
        if (v->uevent_str) {
            snprintf(v->uevent_str, 1024,
                     "HID_ID=%04X:%08X:%08X\n"
                     "HID_NAME=%s\n"
                     "HID_PHYS=%s\n"
                     "HID_UNIQ=%s\n"
                     "MODALIAS=hid:b%04Xg0001v%08Xp%08X\n",
                     bus, vid, pid, nbuf, pbuf, ubuf, bus, vid, pid);
        }
    }
    return v;
}

static struct vi_dev *dev_lookup_hidraw_by_syspath(const char *syspath) {
    json_value *reply = fetch_list_reply();
    if (!reply) return NULL;
    const json_value *devices = json_obj_get(json_obj_get(reply, "result"), "devices");
    struct vi_dev *found = NULL;
    if (devices && devices->t == J_ARR) {
        for (size_t i = 0; i < devices->n_items && !found; i++) {
            const json_value *d = devices->items[i];
            const json_value *hsys = json_obj_get(d, "hidraw_sysname");
            const json_value *hpar = json_obj_get(d, "hid_sysname");
            const char *hsn = hsys && hsys->t == J_STR ? hsys->s : NULL;
            const char *hpn = hpar && hpar->t == J_STR ? hpar->s : NULL;
            if (!hsn || !hpn) continue;
            char sp[512];
            snprintf(sp, sizeof(sp), "/sys/devices/virtual/misc/uhid/%s/hidraw/%s", hpn, hsn);
            if (strcmp(sp, syspath) == 0) found = dev_from_desc_hidraw(d, "add");
        }
    }
    json_free(reply);
    return found;
}

/* ---- udev context ---- */

struct udev *udev_new(void) {
    ensure_init();
    if (g_mode == 0) return real_new ? real_new() : NULL; /* full passthrough */
    struct vi_udev *u = (struct vi_udev *)calloc(1, sizeof(*u));
    if (!u) return NULL;
    u->magic = VI_MAGIC;
    u->ref = 1;
    u->real = real_new ? real_new() : NULL;
    return (struct udev *)u;
}

struct udev *udev_ref(struct udev *u) {
    ensure_init();
    if (is_magic(u, VI_MAGIC)) {
        ((struct vi_udev *)u)->ref++;
        return u;
    }
    return real_ref ? real_ref(u) : u;
}

struct udev *udev_unref(struct udev *u) {
    ensure_init();
    if (is_magic(u, VI_MAGIC)) {
        struct vi_udev *v = (struct vi_udev *)u;
        if (--v->ref > 0) return u;
        if (v->real && real_unref) real_unref(v->real);
        free(v);
        return NULL;
    }
    return real_unref ? real_unref(u) : NULL;
}

/* ---- list ---- */

struct udev_list_entry *udev_list_entry_get_next(struct udev_list_entry *e) {
    ensure_init();
    if (is_magic(e, VI_MAGIC)) return (struct udev_list_entry *)((struct vi_list *)e)->next;
    return real_list_next ? real_list_next(e) : NULL;
}

struct udev_list_entry *udev_list_entry_get_by_name(struct udev_list_entry *e, const char *name) {
    ensure_init();
    if (is_magic(e, VI_MAGIC)) {
        for (struct vi_list *p = (struct vi_list *)e; p; p = p->next)
            if (p->name && strcmp(p->name, name) == 0) return (struct udev_list_entry *)p;
        return NULL;
    }
    return real_list_by_name ? real_list_by_name(e, name) : NULL;
}

const char *udev_list_entry_get_name(struct udev_list_entry *e) {
    ensure_init();
    if (is_magic(e, VI_MAGIC)) return ((struct vi_list *)e)->name;
    return real_list_name ? real_list_name(e) : NULL;
}

const char *udev_list_entry_get_value(struct udev_list_entry *e) {
    ensure_init();
    if (is_magic(e, VI_MAGIC)) return ((struct vi_list *)e)->value;
    return real_list_value ? real_list_value(e) : NULL;
}

/* ---- enumerate ---- */

struct udev_enumerate *udev_enumerate_new(struct udev *u) {
    ensure_init();
    if (g_mode == 0) return real_enum_new ? real_enum_new(u) : NULL; /* passthrough */
    struct vi_enum *e = (struct vi_enum *)calloc(1, sizeof(*e));
    if (!e) return NULL;
    e->magic = VI_MAGIC;
    e->ref = 1;
    e->real = real_enum_new ? real_enum_new(((struct vi_udev *)u)->real) : NULL;
    return (struct udev_enumerate *)e;
}

struct udev_enumerate *udev_enumerate_ref(struct udev_enumerate *e) {
    ensure_init();
    if (is_magic(e, VI_MAGIC)) {
        ((struct vi_enum *)e)->ref++;
        return e;
    }
    return real_enum_ref ? real_enum_ref(e) : e;
}

struct udev_enumerate *udev_enumerate_unref(struct udev_enumerate *e) {
    ensure_init();
    if (is_magic(e, VI_MAGIC)) {
        struct vi_enum *v = (struct vi_enum *)e;
        if (--v->ref > 0) return e;
        if (v->real && real_enum_unref) real_enum_unref(v->real);
        list_free(v->match_subsystems);
        list_free(v->list);
        free(v);
        return NULL;
    }
    return real_enum_unref ? real_enum_unref(e) : NULL;
}

int udev_enumerate_add_match_subsystem(struct udev_enumerate *e, const char *s) {
    ensure_init();
    if (g_mode == 0) return real_enum_add_match_subsystem ? real_enum_add_match_subsystem(e, s) : -1;
    if (is_magic(e, VI_MAGIC)) {
        /* Accumulate: SDL adds "input", "sound" (and SDL3 "video4linux"); a
         * device matches if its subsystem equals any of them. */
        list_add(&((struct vi_enum *)e)->match_subsystems, s, NULL);
    }
    return real_enum_add_match_subsystem ? real_enum_add_match_subsystem(((struct vi_enum *)e)->real, s) : -1;
}

int udev_enumerate_add_match_sysname(struct udev_enumerate *e, const char *s) {
    ensure_init();
    if (g_mode == 0) return real_enum_add_match_sysname ? real_enum_add_match_sysname(e, s) : -1;
    return real_enum_add_match_sysname ? real_enum_add_match_sysname(((struct vi_enum *)e)->real, s) : -1;
}

int udev_enumerate_add_match_property(struct udev_enumerate *e, const char *k, const char *v) {
    ensure_init();
    if (g_mode == 0) return real_enum_add_match_property ? real_enum_add_match_property(e, k, v) : -1;
    return real_enum_add_match_property ? real_enum_add_match_property(((struct vi_enum *)e)->real, k, v) : -1;
}

int udev_enumerate_scan_devices(struct udev_enumerate *e) {
    ensure_init();
    if (g_mode == 0) return real_enum_scan ? real_enum_scan(e) : 0; /* passthrough */
    /* If the real libudev is unavailable (e.g. the shim is loaded as
     * libudev.so.1 itself), treat the real set as empty and still append the
     * virtual devices below. */
    int rc = real_enum_scan ? real_enum_scan(((struct vi_enum *)e)->real) : 0;
    if (rc != 0) return rc;
    struct vi_enum *v = (struct vi_enum *)e;
    list_free(v->list);
    v->list = NULL;
    if (v->real && real_enum_list) {
        void *it = real_enum_list(v->real);
        while (it) {
            const char *name = real_list_name ? real_list_name(it) : NULL;
            const char *value = real_list_value ? real_list_value(it) : NULL;
            if (name) list_add(&v->list, name, value);
            it = real_list_next ? real_list_next(it) : NULL;
        }
    }
    struct vi_list *virt = virtual_devices(v->match_subsystems);
    if (virt) {
        if (!v->list) v->list = virt;
        else {
            struct vi_list *p = v->list;
            while (p->next) p = p->next;
            p->next = virt;
        }
    }
    return 0;
}

struct udev_list_entry *udev_enumerate_get_list_entry(struct udev_enumerate *e) {
    ensure_init();
    if (g_mode == 0) return real_enum_list ? real_enum_list(e) : NULL; /* passthrough */
    if (is_magic(e, VI_MAGIC)) return (struct udev_list_entry *)((struct vi_enum *)e)->list;
    return real_enum_list ? real_enum_list(((struct vi_enum *)e)->real) : NULL;
}

/* ---- device ---- */

/* Fetch the daemon's full reply for op:list (caller json_free's it). */
static json_value *fetch_list_reply(void) {
    const char *path = socket_path();
    if (!path) return NULL;
    int fd = -1;
    if (vi_proto_connect(path, 1000, "admin", &fd) != 0) return NULL;
    json_value *reply = NULL;
    uint32_t id = 1;
    if (vi_proto_rpc(fd, &id, "{\"v\":1,\"id\":0,\"op\":\"list\"}", &reply, NULL) != 0) {
        close(fd);
        return NULL;
    }
    close(fd);
    return reply;
}

static struct vi_dev *dev_lookup(dev_t devnum) {
    json_value *reply = fetch_list_reply();
    if (!reply) return NULL;
    const json_value *devices = json_obj_get(json_obj_get(reply, "result"), "devices");
    struct vi_dev *out = NULL;
    if (devices && devices->t == J_ARR) {
        for (size_t i = 0; i < devices->n_items; i++) {
            const json_value *d = devices->items[i];
            const json_value *xd = json_obj_get(d, "event_devnum");
            int ok = 0;
            unsigned maj = (unsigned)json_as_num(json_obj_get(xd, "major"), &ok);
            unsigned min = (unsigned)json_as_num(json_obj_get(xd, "minor"), &ok);
            if (makedev(maj, min) == devnum) { out = dev_from_desc(d, "add"); break; }
        }
    }
    json_free(reply);
    return out;
}

struct udev_device *udev_device_new_from_syspath(struct udev *u, const char *syspath) {
    ensure_init();
    if (g_mode == 0) return real_dev_new_syspath ? real_dev_new_syspath(u, syspath) : NULL; /* passthrough */
    if (syspath && strncmp(syspath, "/sys/devices/virtual/misc/uhid/", sizeof("/sys/devices/virtual/misc/uhid/") - 1) == 0) {
        struct vi_dev *found = dev_lookup_hidraw_by_syspath(syspath);
        if (getenv("VINPUT_DEBUG_UDEV")) fprintf(stderr, "[vdbg-udev] new_from_syspath hidraw %s -> %p\n", syspath, (void *)found);
        if (found) return (struct udev_device *)found;
    }
    if (syspath && strncmp(syspath, "/sys/devices/virtual/input/", 27) == 0) {
        json_value *reply = fetch_list_reply();
        if (reply) {
            const json_value *devices = json_obj_get(json_obj_get(reply, "result"), "devices");
            struct vi_dev *found = NULL;
            if (devices && devices->t == J_ARR) {
                for (size_t i = 0; i < devices->n_items && !found; i++) {
                    const json_value *d = devices->items[i];
                    const json_value *xs = json_obj_get(d, "input_sysname");
                    const char *sn = xs && xs->t == J_STR ? xs->s : NULL;
                    if (!sn) continue;
                    char sp[256];
                    snprintf(sp, sizeof(sp), "/sys/devices/virtual/input/%s", sn);
                    if (strcmp(sp, syspath) == 0) found = dev_from_desc(d, "add");
                }
            }
            json_free(reply);
            if (found) return (struct udev_device *)found;
        }
    }
    return real_dev_new_syspath ? real_dev_new_syspath(((struct vi_udev *)u)->real, syspath) : NULL;
}

struct udev_device *udev_device_new_from_devnum(struct udev *u, char type, dev_t devnum) {
    ensure_init();
    if (g_mode == 0) return real_dev_new_devnum ? real_dev_new_devnum(u, type, devnum) : NULL; /* passthrough */
    if (major(devnum) == 511 && minor(devnum) >= 1000) {
        json_value *reply = fetch_list_reply();
        if (reply) {
            const json_value *devices = json_obj_get(json_obj_get(reply, "result"), "devices");
            struct vi_dev *found = NULL;
            if (devices && devices->t == J_ARR) {
                for (size_t i = 0; i < devices->n_items && !found; i++) {
                    const json_value *d = devices->items[i];
                    const json_value *xd = json_obj_get(d, "hidraw_devnum");
                    if (!xd) continue;
                    int ok = 0;
                    dev_t dn = makedev((unsigned)json_as_num(json_obj_get(xd, "major"), &ok),
                                       (unsigned)json_as_num(json_obj_get(xd, "minor"), &ok));
                    if (dn == devnum) found = dev_from_desc_hidraw(d, "add");
                }
            }
            json_free(reply);
            if (found) return (struct udev_device *)found;
        }
    }
    if (major(devnum) == 13 && minor(devnum) >= 1000) {
        struct vi_dev *v = dev_lookup(devnum);
        if (v) return (struct udev_device *)v;
    }
    return real_dev_new_devnum ? real_dev_new_devnum(((struct vi_udev *)u)->real, type, devnum) : NULL;
}

struct udev_device *udev_device_new_from_subsystem_sysname(struct udev *u, const char *sub, const char *sys) {
    ensure_init();
    if (g_mode == 0) return real_dev_new_subsys ? real_dev_new_subsys(u, sub, sys) : NULL; /* passthrough */
    if (sub && strcmp(sub, "hidraw") == 0 && sys && strncmp(sys, "hidraw", 6) == 0) {
        json_value *reply = fetch_list_reply();
        if (reply) {
            const json_value *devices = json_obj_get(json_obj_get(reply, "result"), "devices");
            struct vi_dev *found = NULL;
            if (devices && devices->t == J_ARR) {
                for (size_t i = 0; i < devices->n_items && !found; i++) {
                    const json_value *d = devices->items[i];
                    const json_value *xs = json_obj_get(d, "hidraw_sysname");
                    const char *sn = xs && xs->t == J_STR ? xs->s : NULL;
                    if (sn && strcmp(sn, sys) == 0) found = dev_from_desc_hidraw(d, "add");
                }
            }
            json_free(reply);
            if (found) return (struct udev_device *)found;
        }
    }
    if (sub && strcmp(sub, "input") == 0 && sys && strncmp(sys, "input", 5) == 0) {
        json_value *reply = fetch_list_reply();
        if (reply) {
            const json_value *devices = json_obj_get(json_obj_get(reply, "result"), "devices");
            struct vi_dev *found = NULL;
            if (devices && devices->t == J_ARR) {
                for (size_t i = 0; i < devices->n_items && !found; i++) {
                    const json_value *d = devices->items[i];
                    const json_value *xs = json_obj_get(d, "input_sysname");
                    const char *sn = xs && xs->t == J_STR ? xs->s : NULL;
                    if (sn && strcmp(sn, sys) == 0) found = dev_from_desc(d, "add");
                }
            }
            json_free(reply);
            if (found) return (struct udev_device *)found;
        }
    }
    return real_dev_new_subsys ? real_dev_new_subsys(((struct vi_udev *)u)->real, sub, sys) : NULL;
}

struct udev_device *udev_device_ref(struct udev_device *d) {
    ensure_init();
    if (is_magic(d, VI_MAGIC)) {
        ((struct vi_dev *)d)->ref++;
        return d;
    }
    return real_dev_ref ? real_dev_ref(d) : d;
}

struct udev_device *udev_device_unref(struct udev_device *d) {
    ensure_init();
    if (is_magic(d, VI_MAGIC)) {
        struct vi_dev *v = (struct vi_dev *)d;
        if (--v->ref > 0) return d;
        if (v->parent) udev_device_unref((struct udev_device *)v->parent);
        free(v->parent_sysname);
        free(v->uevent_str);
        free(v->syspath);
        free(v->devnode);
        free(v->sysname);
        free(v->subsystem);
        free(v->devtype);
        free(v->driver);
        free(v->action);
        free(v->devpath);
        list_free(v->props);
        free(v);
        return NULL;
    }
    return real_dev_unref ? real_dev_unref(d) : NULL;
}

const char *udev_device_get_syspath(struct udev_device *d) {
    ensure_init();
    if (is_magic(d, VI_MAGIC)) return ((struct vi_dev *)d)->syspath;
    return real_dev_syspath ? real_dev_syspath(d) : NULL;
}

const char *udev_device_get_devnode(struct udev_device *d) {
    ensure_init();
    if (is_magic(d, VI_MAGIC)) return ((struct vi_dev *)d)->devnode;
    return real_dev_devnode ? real_dev_devnode(d) : NULL;
}

const char *udev_device_get_sysname(struct udev_device *d) {
    ensure_init();
    if (is_magic(d, VI_MAGIC)) return ((struct vi_dev *)d)->sysname;
    return real_dev_sysname ? real_dev_sysname(d) : NULL;
}

const char *udev_device_get_subsystem(struct udev_device *d) {
    ensure_init();
    if (is_magic(d, VI_MAGIC)) return ((struct vi_dev *)d)->subsystem;
    return real_dev_subsystem ? real_dev_subsystem(d) : NULL;
}

const char *udev_device_get_devtype(struct udev_device *d) {
    ensure_init();
    if (is_magic(d, VI_MAGIC)) return ((struct vi_dev *)d)->devtype;
    return real_dev_devtype ? real_dev_devtype(d) : NULL;
}

const char *udev_device_get_driver(struct udev_device *d) {
    ensure_init();
    if (is_magic(d, VI_MAGIC)) return ((struct vi_dev *)d)->driver;
    return real_dev_driver ? real_dev_driver(d) : NULL;
}

const char *udev_device_get_action(struct udev_device *d) {
    ensure_init();
    if (is_magic(d, VI_MAGIC)) return ((struct vi_dev *)d)->action;
    return real_dev_action ? real_dev_action(d) : NULL;
}

const char *udev_device_get_devpath(struct udev_device *d) {
    ensure_init();
    if (is_magic(d, VI_MAGIC)) return ((struct vi_dev *)d)->devpath;
    return real_dev_devpath ? real_dev_devpath(d) : NULL;
}

dev_t udev_device_get_devnum(struct udev_device *d) {
    ensure_init();
    if (is_magic(d, VI_MAGIC)) return ((struct vi_dev *)d)->devnum;
    return real_dev_devnum ? real_dev_devnum(d) : (dev_t)0;
}

int udev_device_get_is_initialized(struct udev_device *d) {
    ensure_init();
    if (is_magic(d, VI_MAGIC)) return ((struct vi_dev *)d)->initialized;
    return real_dev_isinit ? real_dev_isinit(d) : 1;
}

unsigned long long udev_device_get_seqnum(struct udev_device *d) {
    ensure_init();
    if (is_magic(d, VI_MAGIC)) return ((struct vi_dev *)d)->seq;
    return real_dev_seqnum ? real_dev_seqnum(d) : 0;
}

const char *udev_device_get_property_value(struct udev_device *d, const char *key) {
    ensure_init();
    if (is_magic(d, VI_MAGIC)) {
        struct vi_dev *v = (struct vi_dev *)d;
        for (struct vi_list *p = v->props; p; p = p->next)
            if (strcmp(p->name, key) == 0) return p->value;
        return NULL;
    }
    return real_dev_get ? real_dev_get(d, key) : NULL;
}

const char *udev_device_get_sysattr_value(struct udev_device *d, const char *key) {
    ensure_init();
    /* Virtual devices are classified via the ID_INPUT_* properties (notably
     * ID_INPUT_JOYSTICK=1), so the sysattr capability walk is not needed and
     * there is no real sysfs to read.  Return NULL for virtual devices; the
     * real library handles everything else. */
    if (is_magic(d, VI_MAGIC)) {
        struct vi_dev *v = (struct vi_dev *)d;
        if (v->uevent_str && key && strcmp(key, "uevent") == 0 &&
            v->subsystem && strcmp(v->subsystem, "hid") == 0)
            return v->uevent_str;
        return NULL;
    }
    return real_dev_sysattr_value ? real_dev_sysattr_value(d, key) : NULL;
}

struct udev_list_entry *udev_device_get_properties_list_entry(struct udev_device *d) {
    ensure_init();
    if (is_magic(d, VI_MAGIC)) return (struct udev_list_entry *)((struct vi_dev *)d)->props;
    return real_dev_props ? real_dev_props(d) : NULL;
}

struct udev_list_entry *udev_device_get_sysattr_list_entry(struct udev_device *d) {
    ensure_init();
    if (is_magic(d, VI_MAGIC)) return NULL;
    return real_dev_sysattrs ? real_dev_sysattrs(d) : NULL;
}

struct udev_list_entry *udev_device_get_devlinks_list_entry(struct udev_device *d) {
    ensure_init();
    if (is_magic(d, VI_MAGIC)) return NULL;
    return real_dev_devlinks ? real_dev_devlinks(d) : NULL;
}

struct udev_device *udev_device_get_parent(struct udev_device *d) {
    ensure_init();
    if (is_magic(d, VI_MAGIC)) return NULL; /* virtual devices are top-level */
    return real_dev_get_parent ? real_dev_get_parent(d) : NULL;
}

struct udev_device *udev_device_get_parent_with_subsystem_devtype(struct udev_device *d, const char *subsystem, const char *devtype) {
    ensure_init();
    /* Virtual devices are top-level (no parent); the capability walk in SDL's
     * guess_device_class() terminates here.  This symbol is required by
     * SDL2/SDL3 SDL_UDEV_load_syms(); without it the global-scope resolution
     * fails and SDL dlopens the real libudev, bypassing the shim. */
    if (is_magic(d, VI_MAGIC)) {
        struct vi_dev *v = (struct vi_dev *)d;
        if (v->subsystem && strcmp(v->subsystem, "hidraw") == 0 &&
            subsystem && strcmp(subsystem, "hid") == 0 &&
            (!devtype || strcmp(devtype, "hid") == 0)) {
            if (!v->parent) {
                struct vi_dev *p = (struct vi_dev *)calloc(1, sizeof(*p));
                if (!p) return NULL;
                p->magic = VI_MAGIC;
                p->ref = 1;
                p->subsystem = xstrdup("hid");
                p->sysname = xstrdup(v->parent_sysname ? v->parent_sysname : "unknown");
                p->syspath = malloc(512);
                snprintf(p->syspath, 512, "/sys/devices/virtual/misc/uhid/%s",
                         v->parent_sysname ? v->parent_sysname : "unknown");
                p->devpath = xstrdup(p->syspath);
                p->initialized = 1;
                if (v->uevent_str) p->uevent_str = xstrdup(v->uevent_str);
                v->parent = p;
            }
            return (struct udev_device *)v->parent;
        }
        return NULL;
    }
    return real_dev_get_parent_ss ? real_dev_get_parent_ss(d, subsystem, devtype) : NULL;
}

/* ---- monitor ---- */

struct udev_monitor *udev_monitor_new_from_netlink(struct udev *u, const char *name) {
    ensure_init();
    if (g_mode == 0) return real_mon_new ? real_mon_new(u, name) : NULL; /* passthrough */
    struct vi_monitor *m = (struct vi_monitor *)calloc(1, sizeof(*m));
    if (!m) return NULL;
    m->magic = VI_MAGIC;
    m->ref = 1;
    m->epfd = -1;
    m->watch_fd = -1;
    m->control_fd = -1;
    m->real = real_mon_new ? real_mon_new(((struct vi_udev *)u)->real, name) : NULL;
    return (struct udev_monitor *)m;
}

struct udev_monitor *udev_monitor_ref(struct udev_monitor *m) {
    ensure_init();
    if (g_mode == 0) return real_mon_ref ? real_mon_ref(m) : m; /* passthrough */
    if (is_magic(m, VI_MAGIC)) {
        ((struct vi_monitor *)m)->ref++;
        return m;
    }
    return real_mon_ref ? real_mon_ref(m) : m;
}

struct udev_monitor *udev_monitor_unref(struct udev_monitor *m) {
    ensure_init();
    if (g_mode == 0) return real_mon_unref ? real_mon_unref(m) : NULL; /* passthrough */
    if (is_magic(m, VI_MAGIC)) {
        struct vi_monitor *v = (struct vi_monitor *)m;
        if (--v->ref > 0) return m;
        if (v->real && real_mon_unref) real_mon_unref(v->real);
        if (v->epfd >= 0) close(v->epfd);
        if (v->watch_fd >= 0) close(v->watch_fd);
        if (v->control_fd >= 0) close(v->control_fd);
        list_free(v->match_subsystems);
        free(v->match_devtype);
        free(v);
        return NULL;
    }
    return real_mon_unref ? real_mon_unref(m) : NULL;
}

int udev_monitor_enable_receiving(struct udev_monitor *m) {
    ensure_init();
    if (!is_magic(m, VI_MAGIC)) return real_mon_enable ? real_mon_enable(m) : -1;
    struct vi_monitor *v = (struct vi_monitor *)m;
    if (v->real && real_mon_enable) real_mon_enable(v->real);
    /* Idempotent: a second call must not leak the previous epfd/control/watch. */
    if (v->epfd >= 0 || v->real_monitor) return 0;
    /* If the broker is unavailable, fall back to the real netlink monitor so
     * that udev_monitor_get_fd() still returns a valid, pollable FD (never a
     * dangling -1).  This keeps ordinary apps working when libvirtualinput is
     * not running. */
    const char *path = socket_path();
    if (!path) { v->real_monitor = 1; return 0; }
    int fd = -1;
    if (vi_proto_connect(path, 1000, "monitor", &fd) != 0) { v->real_monitor = 1; return 0; }
    uint32_t id = 1;
    json_value *reply = NULL;
    int watch = -1;
    if (vi_proto_rpc(fd, &id, "{\"v\":1,\"id\":0,\"op\":\"watch\"}", &reply, &watch) != 0) {
        close(fd);
        v->real_monitor = 1;
        return 0;
    }
    json_free(reply);
    v->control_fd = fd;
    v->watch_fd = watch;
    v->epfd = epoll_create1(EPOLL_CLOEXEC);
    struct epoll_event ev;
    memset(&ev, 0, sizeof(ev));
    ev.events = EPOLLIN;
    ev.data.fd = watch;
    if (v->epfd < 0 || epoll_ctl(v->epfd, EPOLL_CTL_ADD, watch, &ev) != 0) {
        /* Could not set up the virtual monitor: release the broker FDs and
         * fall back to the real netlink monitor.  Return the real result so a
         * genuine failure is reported (never a silent success). */
        if (v->epfd >= 0) { close(v->epfd); v->epfd = -1; }
        close(v->control_fd); v->control_fd = -1;
        close(v->watch_fd); v->watch_fd = -1;
        v->real_monitor = 1;
        return real_mon_enable ? real_mon_enable(v->real) : -1;
    }
    if (v->real && real_mon_getfd) {
        int rfd = real_mon_getfd(v->real);
        if (rfd >= 0) {
            ev.data.fd = rfd;
            epoll_ctl(v->epfd, EPOLL_CTL_ADD, rfd, &ev); /* best effort */
        }
    }
    return 0;
}

int udev_monitor_get_fd(struct udev_monitor *m) {
    ensure_init();
    if (is_magic(m, VI_MAGIC)) {
        struct vi_monitor *v = (struct vi_monitor *)m;
        if (v->real_monitor) return real_mon_getfd ? real_mon_getfd(v->real) : -1;
        if (v->epfd >= 0) return v->epfd;
        /* get_fd before enable_receiving: mirror libudev by exposing the real
         * netlink FD when one is available. */
        return real_mon_getfd ? real_mon_getfd(v->real) : -1;
    }
    return real_mon_getfd ? real_mon_getfd(m) : -1;
}

int udev_monitor_filter_add_match_subsystem_devtype(struct udev_monitor *m, const char *s, const char *d) {
    ensure_init();
    if (g_mode == 0) return real_mon_filter ? real_mon_filter(m, s, d) : -1; /* passthrough */
    if (is_magic(m, VI_MAGIC)) {
        list_add(&((struct vi_monitor *)m)->match_subsystems, s, NULL);
        free(((struct vi_monitor *)m)->match_devtype);
        ((struct vi_monitor *)m)->match_devtype = xstrdup(d);
    }
    return real_mon_filter ? real_mon_filter(((struct vi_monitor *)m)->real, s, d) : -1;
}

struct udev_device *udev_monitor_receive_device(struct udev_monitor *m) {
    ensure_init();
    if (!is_magic(m, VI_MAGIC)) return real_mon_recv ? real_mon_recv(m) : NULL;
    struct vi_monitor *v = (struct vi_monitor *)m;
    if (v->real_monitor) return real_mon_recv ? real_mon_recv(v->real) : NULL;
    if (v->epfd < 0) return NULL;
    struct epoll_event ev[4];
    int n = epoll_wait(v->epfd, ev, 4, 0);
    for (int i = 0; i < n; i++) {
        if (ev[i].data.fd == v->watch_fd) {
            char buf[65536];
            ssize_t len = recv(v->watch_fd, buf, sizeof(buf) - 1, MSG_DONTWAIT);
            if (len == 0) {
                /* Broker closed the watch socket (daemon gone): fall back to
                 * the real netlink monitor for the remaining lifetime. */
                v->real_monitor = 1;
                close(v->control_fd); v->control_fd = -1;
                close(v->watch_fd); v->watch_fd = -1;
                return real_mon_recv ? real_mon_recv(v->real) : NULL;
            }
            if (len < 0) continue;
            buf[len] = '\0';
            json_value *event = NULL;
            if (json_parse(buf, (size_t)len, &event) != 0) continue;
            const char *kind = json_as_str(json_obj_get(event, "event"));
            const json_value *edesc = json_obj_get(event, "descriptor");
            const char *action = kind && strcmp(kind, "remove") == 0 ? "remove" : "add";
            struct vi_dev *dev = NULL;
            /* P16b: a monitor filtered for "hidraw" (only) receives the
             * synthesized hidraw device for the session's primary event. */
            if (edesc && list_has_name(v->match_subsystems, "hidraw") &&
                !list_has_name(v->match_subsystems, "input") &&
                json_obj_get(edesc, "hidraw_node")) {
                dev = dev_from_desc_hidraw(edesc, action);
                json_free(event);
                if (dev) return (struct udev_device *)dev;
                continue;
            }
            dev = dev_from_desc(edesc, action);
            json_free(event);
            if (dev && !match_subsystem_passes(v->match_subsystems, "input")) {
                udev_device_unref((struct udev_device *)dev);
                continue;
            }
            return (struct udev_device *)dev;
        }
    }
    if (v->real && real_mon_recv) return real_mon_recv(v->real);
    return NULL;
}