/* SPDX-License-Identifier: MPL-2.0 */
/* libvinput-preload — libc interposer for libvirtualinput (P1).
 *
 * Only exact virtual paths and registered virtual FDs are intercepted.
 * Everything else is delegated to the next libc implementation with its
 * arguments, return value and errno preserved.  The fast path for ordinary
 * file descriptors is an atomic count plus a bounded table lookup: no IPC,
 * no allocation, no lock.
 */
#define _GNU_SOURCE
#include <dirent.h>
#include <dlfcn.h>
#include <errno.h>
#include <fcntl.h>
#include <limits.h>
#include <linux/input.h>
#include <linux/hidraw.h>
#include <linux/joystick.h>
#include <linux/uinput.h>
#include <pthread.h>
#include <poll.h>
#include <stdarg.h>
#include <stddef.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/ioctl.h>
#include <sys/mman.h>
#include <sys/inotify.h>
#include <sys/auxv.h>
#include <sys/socket.h>
#include <sys/stat.h>
#include <sys/sysmacros.h>
#include <sys/types.h>
#include <sys/un.h>
#include <linux/stat.h>
#include <unistd.h>

#include "json.h"
#include "vi_proto.h"

#define FD_TABLE_SIZE 65536
#define MAX_KEYS 768
#define MAX_ABS 64
#define MAX_REL 64
#define MAX_MSC 32
#define MAX_PROPS 32
#define MAX_FF 32
#define MAX_JOY 64

#define JB(b, s) jb_raw((b), (s), sizeof(s) - 1)

#define KIND_NONE 0
#define KIND_EVDEV 1
#define KIND_JOYDEV 2
#define KIND_UINPUT 3
#define KIND_UHID 4
#define KIND_HIDRAW 5

/* P5 persistent logical device fixed-path encoding (must match vinputd) */
#define PERSIST_DEV_BASE 0x10000u
#define PERSIST_MINOR_BASE 200000u

typedef struct {
    uint16_t code;
    int32_t min, max, fuzz, flat, resolution, initial;
} absrec;

struct vfd {
    int kind;
    int refcount;
    int cloexec;
    int nonblock;
    int control_fd;
    int data_fd;
    int token_fd;
    uint32_t handle_id;
    uint32_t device_id;
    char name[80];
    char phys[128];
    char uniq[128];
    uint16_t bustype, vendor, product, version;
    uint16_t keys[MAX_KEYS];
    int nkeys;
    absrec abs[MAX_ABS];
    int nabs;
    uint16_t rel[MAX_REL];
    int nrel;
    uint16_t msc[MAX_MSC];
    int nmsc;
    uint16_t props[MAX_PROPS];
    int nprops;
    uint16_t ff[MAX_FF];
    int nff;
    uint16_t joy_buttons[MAX_JOY];
    int njoyb;
    uint16_t joy_axes[MAX_JOY];
    int njoya;
    uint32_t ff_effects_max;
    uint32_t next_id;
    /* Serializes control-channel RPCs (send request + recv reply) for this
     * vfd.  dup'd FDs share one `struct vfd`, so concurrent write()/ioctl()/
     * close() calls are serialized here without blocking unrelated devices. */
    pthread_mutex_t rpc_lock;
    /* P5 persistent logical device attach (stage 2) */
    int persistent;            /* attached to a persistent device */
    char persist_profile[32];  /* canonical profile used for detach */
    /* live state cache */
    uint16_t keys_down[MAX_KEYS];
    int32_t abs_value[MAX_ABS];
    /* Type-B multi-touch slot state (for EVIOCGMTSLOTS). */
    int32_t mt_slots[8][64];
    int mt_current_slot;
    int mt_num_slots;
    int removed; /* broker reported the device removed (kernel: ENODEV) */
    /* P16b hidraw kind: minor (>=1000), open access mode, cached report
     * descriptor fetched from the broker at open. */
    uint32_t hidraw_minor;
    int accmode;
    unsigned char *rdesc;
    int rdesc_len;
    /* uinput builder */
    uint16_t ev_bits[2];
    int created;
    int pending_count;
    struct input_event pending[64];
};

static struct vfd *g_table[FD_TABLE_SIZE];
/* Real OS fd backing each virtual fd (closed on close(), per dup). */
static int g_real_fd[FD_TABLE_SIZE];
/* Per-fd FD_CLOEXEC (dup'd fds manage cloexec independently). */
static unsigned char g_cloexec[FD_TABLE_SIZE];
static _Atomic int g_virtual_count;
static int g_ready;
static int g_mode; /* 0 = off, 1 = virtual */
static int g_role; /* bit 0 producer, bit 1 consumer */
static int g_deny_real;
static int g_uinput_gamepad_only;
static int g_persist_mode;
static char g_socket[PATH_MAX];
static pthread_mutex_t g_init_lock = PTHREAD_MUTEX_INITIALIZER;

static int (*real_open)(const char *, int, ...);
static int (*real_open64)(const char *, int, ...);
static int (*real_openat)(int, const char *, int, ...);
static int (*real_openat64)(int, const char *, int, ...);
static int (*real_open_2)(const char *, int);
static int (*real_open64_2)(const char *, int);
static int (*real_openat_2)(int, const char *, int);
static int (*real_openat64_2)(int, const char *, int);
static ssize_t (*real_read)(int, void *, size_t);
static ssize_t (*real_readv)(int, const struct iovec *, int);
static ssize_t (*real_read_chk)(int, void *, size_t, size_t);
static ssize_t (*real_write)(int, const void *, size_t);
static ssize_t (*real_writev)(int, const struct iovec *, int);
static int (*real_ioctl)(int, unsigned long, ...);
static int (*real_close)(int);
static int (*real_dup)(int);
static int (*real_dup2)(int, int);
static int (*real_dup3)(int, int, int);
static int (*real_fcntl)(int, int, ...);
static int (*real_stat)(const char *, struct stat *);
static int (*real_lstat)(const char *, struct stat *);
static int (*real_fstat)(int, struct stat *);
static int (*real_fstatat)(int, const char *, struct stat *, int);
static int (*real_statx)(int, const char *, int, unsigned int, struct statx *);
static int (*real_access)(const char *, int);
static int (*real_faccessat)(int, const char *, int, int);
static DIR *(*real_opendir)(const char *);
static struct dirent *(*real_readdir)(DIR *);
static int (*real_closedir)(DIR *);
static int (*real_scandir)(const char *, struct dirent ***, int (*)(const struct dirent *), int (*)(const struct dirent **, const struct dirent **));
static int (*real_inotify_init1)(int);
static int (*real_inotify_add_watch)(int, const char *, uint32_t);
static int (*real_inotify_rm_watch)(int, int);

static void init_state(void);

static void ensure_init(void) {
    if (g_ready) return;
    pthread_mutex_lock(&g_init_lock);
    if (!g_ready) init_state();
    pthread_mutex_unlock(&g_init_lock);
}

static void *resolve(const char *name) {
    void *p = dlsym(RTLD_NEXT, name);
    return p;
}

static void init_state(void) {
    g_ready = 1;
    const char *mode = getenv("VINPUT_MODE");
    if (!mode || !*mode || strcmp(mode, "off") == 0) {
        g_mode = 0;
    } else if (strcmp(mode, "virtual") == 0) {
        g_mode = 1;
    } else {
        g_mode = 0;
    }
    /* Secure-exec (AT_SECURE: setuid/setgid, file capabilities, or the preload
     * coming from /etc/ld.so.preload into a privileged process): environment
     * variables are still readable, but we must NOT hijack a privileged
     * process's I/O.  Force full delegation. */
    if (getauxval(AT_SECURE) != 0) g_mode = 0;
    const char *role = getenv("VINPUT_ROLE");
    g_role = 3;
    if (role && strcmp(role, "producer") == 0) g_role = 1;
    else if (role && strcmp(role, "consumer") == 0) g_role = 2;
    const char *deny = getenv("VINPUT_REAL_INPUT");
    g_deny_real = deny && strcmp(deny, "deny") == 0;
    const char *pol = getenv("VINPUT_UINPUT_POLICY");
    g_uinput_gamepad_only = pol && strcmp(pol, "gamepad-only") == 0;
    const char *persist = getenv("VINPUT_PERSIST");
    g_persist_mode = persist && strcmp(persist, "1") == 0;

    const char *sock = getenv("VINPUT_SOCKET");
    if (!sock || !*sock) {
        const char *rt = getenv("XDG_RUNTIME_DIR");
        if (rt && *rt)
            snprintf(g_socket, sizeof(g_socket), "%s/libvirtualinput/control.sock", rt);
        else
            g_socket[0] = '\0';
    } else {
        snprintf(g_socket, sizeof(g_socket), "%s", sock);
    }

    real_open = resolve("open");
    real_open64 = resolve("open64");
    real_openat = resolve("openat");
    real_openat64 = resolve("openat64");
    real_open_2 = resolve("__open_2");
    real_open64_2 = resolve("__open64_2");
    real_openat_2 = resolve("__openat_2");
    real_openat64_2 = resolve("__openat64_2");
    real_read = resolve("read");
    real_readv = resolve("readv");
    real_read_chk = resolve("__read_chk");
    real_write = resolve("write");
    real_writev = resolve("writev");
    real_ioctl = resolve("ioctl");
    real_close = resolve("close");
    real_dup = resolve("dup");
    real_dup2 = resolve("dup2");
    real_dup3 = resolve("dup3");
    real_fcntl = resolve("fcntl");
    real_stat = resolve("stat");
    real_lstat = resolve("lstat");
    real_fstat = resolve("fstat");
    real_fstatat = resolve("fstatat");
    real_statx = resolve("statx");
    real_access = resolve("access");
    real_faccessat = resolve("faccessat");
    real_opendir = resolve("opendir");
    real_readdir = resolve("readdir");
    real_closedir = resolve("closedir");
    real_scandir = resolve("scandir");
    real_inotify_init1 = resolve("inotify_init1");
    real_inotify_add_watch = resolve("inotify_add_watch");
    real_inotify_rm_watch = resolve("inotify_rm_watch");
}

/* ---- fd table ---- */

static struct vfd *table_get(int fd) {
    if (fd < 0 || fd >= FD_TABLE_SIZE) return NULL;
    return __atomic_load_n(&g_table[fd], __ATOMIC_ACQUIRE);
}

static void table_put(int fd, struct vfd *v, int real_fd) {
    if (fd < 0 || fd >= FD_TABLE_SIZE) return;
    struct vfd *cur = __atomic_load_n(&g_table[fd], __ATOMIC_ACQUIRE);
    g_real_fd[fd] = real_fd;
    __atomic_store_n(&g_table[fd], v, __ATOMIC_RELEASE);
    if (v && !cur) __atomic_add_fetch(&g_virtual_count, 1, __ATOMIC_ACQ_REL);
}

/* Remove a virtual fd from the table and return its real OS fd (or -1). */
static int table_remove(int fd) {
    if (fd < 0 || fd >= FD_TABLE_SIZE) return -1;
    struct vfd *v = __atomic_exchange_n(&g_table[fd], NULL, __ATOMIC_ACQ_REL);
    if (v) __atomic_sub_fetch(&g_virtual_count, 1, __ATOMIC_ACQ_REL);
    int real_fd = g_real_fd[fd];
    g_real_fd[fd] = -1;
    return real_fd;
}

static int real_fd_of(int fd) {
    if (fd < 0 || fd >= FD_TABLE_SIZE) return -1;
    return g_real_fd[fd];
}

static bool is_virtual_fd(int fd) {
    if (__atomic_load_n(&g_virtual_count, __ATOMIC_ACQUIRE) == 0) return false;
    return table_get(fd) != NULL;
}

/* ---- path classification ---- */

static int parse_index(const char *s, size_t len, unsigned *out) {
    if (len == 0) return -1;
    unsigned v = 0;
    for (size_t i = 0; i < len; i++) {
        if (s[i] < '0' || s[i] > '9') return -1;
        v = v * 10 + (unsigned)(s[i] - '0');
        if (v > 1000000) return -1;
    }
    *out = v;
    return 0;
}

/* Returns 1 for a virtual node, 0 otherwise. */
static int classify(const char *path, int *is_uinput, int *is_joy, uint32_t *devid) {
    *is_uinput = 0;
    *is_joy = 0;
    if (!path) return 0;
    if (strcmp(path, "/dev/uinput") == 0 || strcmp(path, "/dev/input/uinput") == 0) {
        *is_uinput = 1;
        return 1;
    }
    /* P5 persistent logical devices: fixed paths, distinct per kind.
     * devid = PERSIST_DEV_BASE + slot (0=keyboard,1=rel,2=abs) so callers
     * can detect persistent nodes (devid >= PERSIST_DEV_BASE) and derive the
     * same fixed devnum as the broker. */
    if (strcmp(path, "/dev/input/vinput-keyboard") == 0) { *devid = PERSIST_DEV_BASE + 0; return 1; }
    if (strcmp(path, "/dev/input/vinput-mouse-rel") == 0) { *devid = PERSIST_DEV_BASE + 1; return 1; }
    if (strcmp(path, "/dev/input/vinput-mouse-abs") == 0) { *devid = PERSIST_DEV_BASE + 2; return 1; }
    if (strcmp(path, "/dev/input/vinput-gamepad0") == 0) { *devid = PERSIST_DEV_BASE + 3; return 1; }
    /* SDL evdev discovery scans event<N> names only; slot0 also answers
     * under its persist evdev minor alias (200000 + 2*3). */
    if (strcmp(path, "/dev/input/event200006") == 0) { *devid = PERSIST_DEV_BASE + 3; return 1; }
    const char *rest = NULL;
    int joy = 0;
    if (strncmp(path, "/dev/input/event", 16) == 0) {
        rest = path + 16;
    } else if (strncmp(path, "/dev/input/js", 13) == 0) {
        rest = path + 13;
        joy = 1;
    } else {
        return 0;
    }
    unsigned n;
    if (parse_index(rest, strlen(rest), &n) != 0) return 0;
    if (n < 1000 || (n - 1000) % 2 != 0) return 0;
    *is_joy = joy;
    *devid = (n - 1000) / 2 + 1;
    return 1;
}

/* Virtual hidraw nodes: /dev/hidraw<minor>, minor >= 1000 (broker ledger). */
static int classify_hidraw(const char *path, uint32_t *minor_out) {
    if (!path || strncmp(path, "/dev/hidraw", 11) != 0) return 0;
    unsigned n;
    if (parse_index(path + 11, strlen(path + 11), &n) != 0) return 0;
    if (n < 1000) return 0;
    if (minor_out) *minor_out = n;
    return 1;
}

static int is_real_input_path(const char *path) {
    if (!path) return 0;
    if (strncmp(path, "/dev/input/event", 16) == 0) {
        unsigned n;
        if (parse_index(path + 16, strlen(path + 16), &n) == 0 && n < 1000) return 1;
    }
    if (strncmp(path, "/dev/input/js", 13) == 0) {
        unsigned n;
        if (parse_index(path + 13, strlen(path + 13), &n) == 0 && n < 1000) return 1;
    }
    if (strncmp(path, "/dev/hidraw", 11) == 0) {
        unsigned n;
        if (parse_index(path + 11, strlen(path + 11), &n) == 0 && n < 1000) return 1;
    }
    if (strcmp(path, "/dev/input/mice") == 0 || strcmp(path, "/dev/input/mouse") == 0)
        return 1;
    if (strncmp(path, "/dev/input/mouse", 16) == 0) {
        unsigned n;
        if (parse_index(path + 16, strlen(path + 16), &n) == 0 && n < 1000) return 1;
    }
    if (strncmp(path, "/dev/input/by-id/", 17) == 0) return 1;
    if (strncmp(path, "/dev/input/by-path/", 19) == 0) return 1;
    return 0;
}

/* In virtual mode with VINPUT_REAL_INPUT=deny, never fall back to the real
 * /dev/uhid node (consumers/off keep prior behaviour; producers use the
 * virtual node). */
static int uhid_real_denied(const char *path) {
    return g_mode == 1 && g_deny_real && path && strcmp(path, "/dev/uhid") == 0;
}

/* ---- descriptor helpers ---- */

static int json_u16_array(const json_value *v, uint16_t *out, int max) {
    if (!v || v->t != J_ARR) return 0;
    int n = 0;
    for (size_t i = 0; i < v->n_items && n < max; i++) {
        int ok = 0;
        long long x = json_as_num(v->items[i], &ok);
        if (!ok || x < 0 || x > 0xffff) continue;
        out[n++] = (uint16_t)x;
    }
    return n;
}

static void vfd_load_desc(struct vfd *v, const json_value *desc) {
    const json_value *x;
    int ok = 0;
    if (!desc || desc->t != J_OBJ) return;
    x = json_obj_get(desc, "name");
    if (x && x->t == J_STR) snprintf(v->name, sizeof(v->name), "%s", x->s);
    x = json_obj_get(desc, "phys");
    if (x && x->t == J_STR) snprintf(v->phys, sizeof(v->phys), "%s", x->s);
    x = json_obj_get(desc, "uniq");
    if (x && x->t == J_STR) snprintf(v->uniq, sizeof(v->uniq), "%s", x->s);
    x = json_obj_get(desc, "bustype");
    v->bustype = (uint16_t)json_as_num(x, &ok);
    x = json_obj_get(desc, "vendor");
    v->vendor = (uint16_t)json_as_num(x, &ok);
    x = json_obj_get(desc, "product");
    v->product = (uint16_t)json_as_num(x, &ok);
    x = json_obj_get(desc, "version");
    v->version = (uint16_t)json_as_num(x, &ok);
    v->nkeys = json_u16_array(json_obj_get(desc, "keys"), v->keys, MAX_KEYS);
    v->nrel = json_u16_array(json_obj_get(desc, "rel"), v->rel, MAX_REL);
    v->nmsc = json_u16_array(json_obj_get(desc, "msc"), v->msc, MAX_MSC);
    v->nprops = json_u16_array(json_obj_get(desc, "props"), v->props, MAX_PROPS);
    v->nff = json_u16_array(json_obj_get(desc, "ff"), v->ff, MAX_FF);
    if (v->nff == 0 && v->ff_effects_max) v->nff = 1;
    v->njoyb = json_u16_array(json_obj_get(desc, "joy_buttons"), v->joy_buttons, MAX_JOY);
    v->njoya = json_u16_array(json_obj_get(desc, "joy_axes"), v->joy_axes, MAX_JOY);
    x = json_obj_get(desc, "ff_effects_max");
    v->ff_effects_max = (uint32_t)json_as_num(x, &ok);
    const json_value *abs = json_obj_get(desc, "abs");
    v->nabs = 0;
    if (abs && abs->t == J_ARR) {
        for (size_t i = 0; i < abs->n_items && v->nabs < MAX_ABS; i++) {
            const json_value *a = abs->items[i];
            if (a->t != J_OBJ) continue;
            absrec *r = &v->abs[v->nabs];
            r->code = (uint16_t)json_as_num(json_obj_get(a, "code"), &ok);
            r->min = (int32_t)json_as_num(json_obj_get(a, "min"), &ok);
            r->max = (int32_t)json_as_num(json_obj_get(a, "max"), &ok);
            r->fuzz = (int32_t)json_as_num(json_obj_get(a, "fuzz"), &ok);
            r->flat = (int32_t)json_as_num(json_obj_get(a, "flat"), &ok);
            r->resolution = (int32_t)json_as_num(json_obj_get(a, "resolution"), &ok);
            r->initial = (int32_t)json_as_num(json_obj_get(a, "initial"), &ok);
            v->abs_value[v->nabs] = r->initial;
            v->nabs++;
        }
    }
    /* Derive MT slot count from ABS_MT_SLOT range; tracking IDs start at -1
     * (kernel input-mt initial slot state). */
    v->mt_num_slots = 0;
    v->mt_current_slot = 0;
    for (int i = 0; i < v->nabs; i++) {
        if (v->abs[i].code == ABS_MT_SLOT) {
            int n = (int)v->abs[i].max + 1;
            if (n > 8) n = 8;
            if (n > 0) v->mt_num_slots = n;
        }
    }
    for (int s2 = 0; s2 < 8; s2++)
        for (int c2 = 0; c2 < 64; c2++)
            v->mt_slots[s2][c2] = (c2 == ABS_MT_TRACKING_ID) ? -1 : 0;
}

static int abs_index(const struct vfd *v, uint16_t code) {
    for (int i = 0; i < v->nabs; i++)
        if (v->abs[i].code == code) return i;
    return -1;
}

/* ---- virtual open ---- */

static struct vfd *vfd_new(void) {
    struct vfd *v = (struct vfd *)calloc(1, sizeof(*v));
    if (v) pthread_mutex_init(&v->rpc_lock, NULL);
    return v;
}

static int virtual_open(const char *path, int flags, mode_t mode) {
    (void)mode;
    int is_uinput, is_joy;
    uint32_t devid;
    if (strcmp(path, "/dev/uhid") == 0) {
        if (!(g_role & 1)) { errno = EACCES; return -1; }
        int control = -1;
        int rc = vi_proto_connect(g_socket, 1000, "producer", &control);
        if (rc != 0) { errno = -rc; return -1; }
        int sv[2];
        if (socketpair(AF_UNIX, SOCK_SEQPACKET | SOCK_CLOEXEC, 0, sv) != 0) {
            int e = errno; close(control); errno = e; return -1;
        }
        char req[128];
        snprintf(req, sizeof(req), "{\"v\":1,\"id\":0,\"op\":\"uhid_open\"}");
        json_value *reply = NULL;
        uint32_t id = 1;
        rc = vi_proto_rpc_fd(control, &id, req, &reply, NULL, sv[1]);
        close(sv[1]); /* broker owns the peer; we use sv[0] for read+write */
        if (rc != 0) {
            if (reply) json_free(reply);
            close(control); close(sv[0]);
            errno = rc ? -rc : EIO; return -1;
        }
        int ok = 0;
        long long sid = json_as_num(json_obj_get(json_obj_get(reply, "result"), "session_id"), &ok);
        json_free(reply);
        if (!ok) { close(control); close(sv[0]); errno = EIO; return -1; }
        struct vfd *v = vfd_new();
        if (!v) {
            close(control); close(sv[0]);
            errno = ENOMEM; return -1;
        }
        v->kind = KIND_UHID;
        v->refcount = 1;
        v->control_fd = control;
        v->data_fd = sv[0]; /* async events (broker -> producer) */
        v->token_fd = -1;   /* peer sent to broker, not owned */
        v->handle_id = (uint32_t)sid;
        v->nonblock = (flags & O_NONBLOCK) != 0;
        v->cloexec = 1;
        if (v->nonblock) {
            int fl = fcntl(sv[0], F_GETFL);
            if (fl >= 0) fcntl(sv[0], F_SETFL, fl | O_NONBLOCK);
        }
        table_put(sv[0], v, sv[0]);
        g_cloexec[sv[0]] = (unsigned char)v->cloexec;
        if (getenv("VINPUT_DEBUG")) fprintf(stderr, "[vdbg] uhid open sv0=%d control=%d\n", sv[0], control);
        return sv[0];
    }
    {
        uint32_t hminor = 0;
        if (classify_hidraw(path, &hminor)) {
            if (!(g_role & 2)) { errno = EACCES; return -1; }
            if (!g_socket[0]) { errno = ENOENT; return -1; }
            int control = -1;
            int rc = vi_proto_connect(g_socket, 1000, "reader", &control);
            if (rc != 0) { errno = -rc; return -1; }
            char req[256];
            snprintf(req, sizeof(req),
                     "{\"v\":1,\"id\":0,\"op\":\"open\",\"path\":\"%s\",\"access\":\"%s\"}",
                     path, (flags & O_ACCMODE) == O_RDONLY ? "ro" : "rw");
            json_value *reply = NULL;
            int data_fd = -1;
            uint32_t next_id = 1;
            rc = vi_proto_rpc(control, &next_id, req, &reply, &data_fd);
            if (rc != 0) { close(control); errno = -rc; return -1; }
            struct vfd *v = vfd_new();
            if (!v) { close(control); close(data_fd); json_free(reply); errno = ENOMEM; return -1; }
            v->kind = KIND_HIDRAW;
            v->refcount = 1;
            v->control_fd = control;
            v->data_fd = data_fd;
            v->token_fd = -1;
            v->nonblock = (flags & O_NONBLOCK) != 0;
            v->cloexec = (flags & O_CLOEXEC) != 0;
            v->accmode = flags & O_ACCMODE;
            v->hidraw_minor = hminor;
            {
                const json_value *result = json_obj_get(reply, "result");
                int okh = 0;
                v->handle_id = (uint32_t)json_as_num(json_obj_get(result, "handle_id"), &okh);
                vfd_load_desc(v, json_obj_get(result, "descriptor"));
            }
            json_free(reply);
            /* Fetch the report descriptor for HIDIOCGRDESC. */
            {
                char rreq[256];
                snprintf(rreq, sizeof(rreq),
                         "{\"v\":1,\"id\":0,\"op\":\"hidraw_rdesc\",\"handle_id\":%u}",
                         (unsigned)v->handle_id);
                json_value *rreply = NULL;
                uint32_t rid = 1;
                pthread_mutex_lock(&v->rpc_lock);
                int rrc = vi_proto_rpc(control, &rid, rreq, &rreply, NULL);
                pthread_mutex_unlock(&v->rpc_lock);
                if (rrc != 0 || !rreply) {
                    if (rreply) json_free(rreply);
                    close(control); close(data_fd); free(v);
                    errno = EIO;
                    return -1;
                }
                const json_value *rres = json_obj_get(rreply, "result");
                const json_value *hx = json_obj_get(rres, "data_hex");
                int okd = 0;
                long long dsz = json_as_num(json_obj_get(rres, "size"), &okd);
                if (okd && hx && hx->t == J_STR && dsz > 0 && dsz <= 4096) {
                    v->rdesc = malloc((size_t)dsz);
                    if (v->rdesc) {
                        const char *h = hx->s;
                        int good = 1;
                        for (long long i = 0; i < dsz; i++) {
                            char tmp[3] = {h[2 * i], h[2 * i + 1], 0};
                            char *endp = NULL;
                            long val = strtol(tmp, &endp, 16);
                            if (endp == tmp) { good = 0; break; }
                            v->rdesc[i] = (unsigned char)val;
                        }
                        if (good) v->rdesc_len = (int)dsz;
                        else { free(v->rdesc); v->rdesc = NULL; }
                    }
                }
                json_free(rreply);
                if (!v->rdesc) {
                    close(control); close(data_fd); free(v);
                    errno = EIO;
                    return -1;
                }
            }
            int nf = fcntl(data_fd, F_GETFL);
            if (nf >= 0 && (flags & O_NONBLOCK)) fcntl(data_fd, F_SETFL, nf | O_NONBLOCK);
            table_put(data_fd, v, data_fd);
            g_cloexec[data_fd] = (unsigned char)v->cloexec;
            return data_fd;
        }
    }
    if (!classify(path, &is_uinput, &is_joy, &devid)) return -1;
    if (!g_socket[0]) {
        errno = ENOENT;
        return -1;
    }
    if (is_uinput) {
        if (!(g_role & 1)) {
            errno = EACCES;
            return -1;
        }
        int control = -1;
        int rc = vi_proto_connect(g_socket, 1000, "producer", &control);
        if (rc != 0) {
            errno = -rc;
            return -1;
        }
        int sv[2];
        if (socketpair(AF_UNIX, SOCK_SEQPACKET | SOCK_CLOEXEC, 0, sv) != 0) {
            int e = errno;
            close(control);
            errno = e;
            return -1;
        }
        struct vfd *v = vfd_new();
        if (!v) {
            close(control);
            close(sv[0]);
            close(sv[1]);
            errno = ENOMEM;
            return -1;
        }
        v->kind = KIND_UINPUT;
        v->refcount = 1;
        v->control_fd = control;
        v->data_fd = sv[0];
        v->token_fd = sv[1];
        v->nonblock = (flags & O_NONBLOCK) != 0;
        v->cloexec = 1;
        table_put(sv[0], v, sv[0]);
        g_cloexec[sv[0]] = 1;
        return sv[0];
    }
    if (!(g_role & 2)) {
        errno = EACCES;
        return -1;
    }
    int control = -1;
    int rc = vi_proto_connect(g_socket, 1000, "reader", &control);
    if (rc != 0) {
        errno = -rc;
        return -1;
    }
    char req[256];
    snprintf(req, sizeof(req),
             "{\"v\":1,\"id\":0,\"op\":\"open\",\"path\":\"%s\",\"access\":\"%s\"}",
             path, (flags & O_ACCMODE) == O_RDONLY ? "ro" : "rw");
    json_value *reply = NULL;
    int data_fd = -1;
    uint32_t next_id = 1;
    rc = vi_proto_rpc(control, &next_id, req, &reply, &data_fd);
    if (rc != 0) {
        close(control);
        errno = -rc;
        return -1;
    }
    struct vfd *v = vfd_new();
    if (!v) {
        close(control);
        close(data_fd);
        json_free(reply);
        errno = ENOMEM;
        return -1;
    }
    v->kind = is_joy ? KIND_JOYDEV : KIND_EVDEV;
    v->refcount = 1;
    v->control_fd = control;
    v->data_fd = data_fd;
    v->token_fd = -1; /* not owned (uinput uses a real socketpair FD) */
    v->handle_id = (uint32_t)json_as_num(json_obj_get(json_obj_get(reply, "result"), "handle_id"), &rc);
    v->device_id = devid;
    vfd_load_desc(v, json_obj_get(json_obj_get(reply, "result"), "descriptor"));
    json_free(reply);
    int nf = fcntl(data_fd, F_GETFL);
    if (nf >= 0 && (flags & O_NONBLOCK)) fcntl(data_fd, F_SETFL, nf | O_NONBLOCK);
    table_put(data_fd, v, data_fd);
    g_cloexec[data_fd] = (unsigned char)v->cloexec;
    {
        static _Atomic int vdbg = -1;
        if (__atomic_load_n(&vdbg, __ATOMIC_RELAXED) < 0)
            __atomic_store_n(&vdbg, (getenv("VINPUT_DEBUG") && getenv("VINPUT_DEBUG")[0] && strcmp(getenv("VINPUT_DEBUG"), "0") != 0) ? 1 : 0, __ATOMIC_RELAXED);
        if (__atomic_load_n(&vdbg, __ATOMIC_RELAXED)) {
            int saved = errno;
            fprintf(stderr, "[vdbg] virtual_open path=%s dev=%u handle=%u fd=%d flags=%x nb=%d\n",
                    path, devid, v->handle_id, data_fd, flags, v->nonblock);
            errno = saved;
        }
    }
    return data_fd;
}

/* ---- read conversion ---- */

static int fill_native(struct vfd *v, const unsigned char *pkt, void *out) {
    uint64_t ts;
    uint16_t type, code;
    int32_t value;
    memcpy(&ts, pkt, 8);
    memcpy(&type, pkt + 8, 2);
    memcpy(&code, pkt + 10, 2);
    memcpy(&value, pkt + 12, 4);
    if (v->kind == KIND_JOYDEV) {
        struct js_event *e = (struct js_event *)out;
        e->time = (uint32_t)(ts / 1000000u);
        e->value = (int16_t)value;
        e->type = (uint8_t)type;
        e->number = (uint8_t)code;
        if (e->type & JS_EVENT_INIT) {
            /* INIT records describe state, not a change. */
        } else if (e->type == JS_EVENT_BUTTON) {
            /* number is the logical button index */
        }
        return (int)sizeof(*e);
    }
    struct input_event *e = (struct input_event *)out;
    e->time.tv_sec = (time_t)(ts / 1000000000u);
    e->time.tv_usec = (suseconds_t)((ts % 1000000000u) / 1000u);
    e->type = type;
    e->code = code;
    e->value = value;
    if (type == EV_KEY && code < MAX_KEYS) {
        if (value == 1) v->keys_down[code] = 1;
        else if (value == 0) v->keys_down[code] = 0;
    } else if (type == EV_ABS) {
        int i = abs_index(v, code);
        if (i >= 0) v->abs_value[i] = value;
        if (code == ABS_MT_SLOT) {
            if (value >= 0 && value < 8) v->mt_current_slot = (int)value;
        } else if (code >= 0x30 && code <= 0x3D && v->mt_num_slots > 0) {
            int sl = v->mt_current_slot;
            if (sl >= 0 && sl < 8) v->mt_slots[sl][code] = value;
        }
    }
    return (int)sizeof(*e);
}

static int read_one(int real_fd, struct vfd *v, void *out, int nonblock) {
    unsigned char pkt[16];
    ssize_t n;
    do {
        n = recv(real_fd, pkt, sizeof(pkt), nonblock ? MSG_DONTWAIT : 0);
    } while (n < 0 && errno == EINTR);
    static _Atomic int vdbg = -1;
    if (__atomic_load_n(&vdbg, __ATOMIC_RELAXED) < 0)
        __atomic_store_n(&vdbg, (getenv("VINPUT_DEBUG") && getenv("VINPUT_DEBUG")[0] && strcmp(getenv("VINPUT_DEBUG"), "0") != 0) ? 1 : 0, __ATOMIC_RELAXED);
    if (__atomic_load_n(&vdbg, __ATOMIC_RELAXED)) {
        int saved = errno;
        fprintf(stderr, "[vdbg] read_one dev=%u fd=%d nb=%d n=%zd errno=%d\n",
                v->device_id, real_fd, nonblock, n, n < 0 ? saved : 0);
        errno = saved;
    }
    if (n == 0) {
        v->removed = 1;
        errno = ENODEV;
        return -1;
    }
    if (n < 0) return -1;
    if (n != (ssize_t)sizeof(pkt)) {
        errno = EIO;
        return -1;
    }
    return fill_native(v, pkt, out);
}

static ssize_t read_virtual(int fd, void *buf, size_t count) {
    struct vfd *v = table_get(fd);
    if (!v) return -1;
    if (count == 0) return 0;
    size_t rec = (v->kind == KIND_JOYDEV) ? sizeof(struct js_event)
                                          : sizeof(struct input_event);
    if (count < rec) {
        errno = EINVAL;
        return -1;
    }
    size_t done = 0;
    int nonblock = v->nonblock;
    int real_fd = real_fd_of(fd);
    int n = read_one(real_fd, v, (char *)buf, nonblock);
    if (n < 0) return -1;
    done += (size_t)n;
    while (done + rec <= count) {
        n = read_one(real_fd, v, (char *)buf + done, 1);
        if (n < 0) {
            if (errno == EAGAIN || errno == EWOULDBLOCK) break;
            return -1;
        }
        done += (size_t)n;
    }
    return (ssize_t)done;
}

/* ---- ioctl ---- */

static void vi_set_bit(unsigned char *bits, size_t len, unsigned code) {
    size_t byte = code / 8;
    if (byte < len) bits[byte] |= (unsigned char)(1u << (code % 8));
}

/* Query the broker for the authoritative current device state
 * (op_state). The broker is the single source of truth; state queries
 * never consume queued events (except the kernel EVIOCGKEY pruning of
 * this client's queued EV_KEY events when prune_ev >= 0).
 *
 * Distinguishes device removal from transient RPC failure: a broker
 * error reply with errno ENODEV/EBADF marks the fd removed (*gone=1);
 * a transport/protocol failure leaves *gone=0 so the caller can fail
 * the ioctl with EIO instead of returning stale cache as current state.
 * Returns the parsed reply (caller frees) or NULL. */
static json_value *query_broker_state_ex(struct vfd *v, int prune_ev, int *gone) {
    char reqj[320];
    if (prune_ev >= 0) {
        snprintf(reqj, sizeof(reqj),
                 "{\"v\":1,\"id\":0,\"op\":\"state\",\"handle_id\":%u,\"prune_ev\":%d}",
                 (unsigned)v->handle_id, prune_ev);
    } else {
        snprintf(reqj, sizeof(reqj),
                 "{\"v\":1,\"id\":0,\"op\":\"state\",\"handle_id\":%u}",
                 (unsigned)v->handle_id);
    }
    json_value *reply = NULL;
    pthread_mutex_lock(&v->rpc_lock);
    uint32_t id = ++v->next_id;
    int rc = vi_proto_rpc(v->control_fd, &id, reqj, &reply, NULL);
    pthread_mutex_unlock(&v->rpc_lock);
    if (gone) *gone = 0;
    if (rc != 0 || !reply) {
        if (reply) json_free(reply);
        /* vi_proto_rpc maps broker error replies to -errno without
         * delivering the reply; ENODEV/EBADF there mean the device or
         * handle is gone, anything else is a transient failure. */
        if (rc == -ENODEV || rc == -EBADF) {
            v->removed = 1;
            if (gone) *gone = 1;
        }
        return NULL;
    }
    {
        const json_value *okv = json_obj_get(reply, "ok");
        if (okv && okv->t == J_BOOL && !okv->b) {
            int berr = 0, eok = 0;
            long long be = json_as_num(json_obj_get(reply, "errno"), &eok);
            if (eok) berr = (int)be;
            if (berr == ENODEV || berr == EBADF) {
                v->removed = 1;
                if (gone) *gone = 1;
            }
            json_free(reply);
            return NULL;
        }
    }
    return reply;
}

/* Kernel evdev_ioctl_handler gate: once the device is gone (or revoked),
 * every ioctl fails with ENODEV. A transient broker failure is reported
 * as EIO rather than serving stale cached state. The wrapper below takes
 * one broker state snapshot per ioctl call and hands it to the handlers,
 * so each call performs a single RPC with a consistent snapshot. */
static int evdev_ioctl_inner(struct vfd *v, unsigned long req, void *arg, json_value *st);

/* Kernel bits_to_user length: BITS_TO_LONGS(maxbit) * sizeof(long),
 * capped at the user buffer length. */
static size_t bits_to_longs_bytes(unsigned int maxbit) {
    size_t per = sizeof(long) * 8;
    return ((maxbit + per - 1) / per) * sizeof(long);
}

/* ---- hidraw (P16b) ---- */

/* One read returns at most one report; a short user buffer truncates the
 * report and discards the remainder (SEQPACKET semantics match the
 * kernel hidraw ring behaviour). EOF after device removal yields EIO
 * once the queue is drained (kernel: waiting readers get -EIO). */
static ssize_t hidraw_read(int fd, struct vfd *v, void *buf, size_t count) {
    if (count == 0) return 0;
    int real_fd = real_fd_of(fd);
    unsigned char pkt[4224];
    for (;;) {
        int flags = v->nonblock ? MSG_DONTWAIT : 0;
        ssize_t n = recv(real_fd, pkt, sizeof(pkt), flags);
        if (n < 0 && errno == EINTR) continue;
        if (n == 0) {
            v->removed = 1;
            errno = EIO;
            return -1;
        }
        if (n < 0) return -1;
        size_t cpy = (size_t)n < count ? (size_t)n : count;
        memcpy(buf, pkt, cpy);
        return (ssize_t)cpy;
    }
}

static ssize_t hidraw_write(struct vfd *v, const void *buf, size_t count) {
    if (v->accmode == O_RDONLY) { errno = EBADF; return -1; }
    /* Kernel hidraw_send_report: count < 2 -> EINVAL, count >
     * HID_MAX_BUFFER_SIZE (16384) -> EINVAL; uhid output layer then
     * rejects count > UHID_DATA_MAX (4096) with EINVAL as well. */
    if (count < 2 || count > 4096) { errno = EINVAL; return -1; }
    if (v->removed) { errno = ENODEV; return -1; }
    char *hex = (char *)malloc(count * 2 + 1);
    char *req = (char *)malloc(count * 2 + 256);
    if (!hex || !req) { free(hex); free(req); errno = ENOMEM; return -1; }
    static const char hexd[] = "0123456789abcdef";
    const unsigned char *p = (const unsigned char *)buf;
    for (size_t i = 0; i < count; i++) {
        hex[2 * i] = hexd[p[i] >> 4];
        hex[2 * i + 1] = hexd[p[i] & 15];
    }
    hex[count * 2] = '\0';
    snprintf(req, count * 2 + 256,
             "{\"v\":1,\"id\":0,\"op\":\"hidraw_write\",\"handle_id\":%u,\"data_hex\":\"%s\"}",
             (unsigned)v->handle_id, hex);
    free(hex);
    json_value *reply = NULL;
    pthread_mutex_lock(&v->rpc_lock);
    uint32_t id = ++v->next_id;
    int rc = vi_proto_rpc(v->control_fd, &id, req, &reply, NULL);
    pthread_mutex_unlock(&v->rpc_lock);
    free(req);
    if (reply) json_free(reply);
    if (rc != 0) {
        if (rc == -ENODEV || rc == -EBADF) v->removed = 1;
        errno = -rc;
        return -1;
    }
    return (ssize_t)count;
}

static void hex_encode(const unsigned char *p, size_t n, char *out) {
    static const char hexd[] = "0123456789abcdef";
    for (size_t i = 0; i < n; i++) {
        out[2 * i] = hexd[p[i] >> 4];
        out[2 * i + 1] = hexd[p[i] & 15];
    }
    out[2 * n] = '\0';
}

static int hidraw_ioctl(struct vfd *v, unsigned long req, void *arg) {
    /* Kernel gate: removed/revoked -> ENODEV for every ioctl. */
    if (v->removed) { errno = ENODEV; return -1; }
    {
        int gone = 0;
        json_value *st = query_broker_state_ex(v, -1, &gone);
        if (gone) { errno = ENODEV; return -1; }
        if (!st) { errno = EIO; return -1; }
        json_free(st);
    }
    if (_IOC_TYPE(req) != 'H') { errno = EINVAL; return -1; }
    unsigned nr = _IOC_NR(req);
    if (nr == 0 || nr > _IOC_NR(HIDIOCREVOKE)) { errno = ENOTTY; return -1; }
    size_t len = _IOC_SIZE(req);
    unsigned masked = req & ~IOCSIZE_MASK;
    if (masked == ((unsigned long)HIDIOCGRDESCSIZE & ~(unsigned long)IOCSIZE_MASK)) {
        if (len < sizeof(int)) { errno = EINVAL; return -1; }
        *(int *)arg = v->rdesc_len;
        return 0;
    }
    if (masked == ((unsigned long)HIDIOCGRDESC & ~(unsigned long)IOCSIZE_MASK)) {
        if (len < sizeof(__u32)) { errno = EINVAL; return -1; }
        __u32 ulen = *( __u32 *)arg;
        if (ulen > 4095) { errno = EINVAL; return -1; }
        size_t cpy = (size_t)v->rdesc_len < ulen ? (size_t)v->rdesc_len : ulen;
        if (v->rdesc && cpy) memcpy((unsigned char *)arg + sizeof(__u32), v->rdesc, cpy);
        return 0;
    }
    if (masked == ((unsigned long)HIDIOCGRAWINFO & ~(unsigned long)IOCSIZE_MASK)) {
        if (len < sizeof(struct hidraw_devinfo)) { errno = EINVAL; return -1; }
        struct hidraw_devinfo *di = (struct hidraw_devinfo *)arg;
        di->bustype = v->bustype;
        di->vendor = (short)v->vendor;
        di->product = (short)v->product;
        return 0;
    }
    if (nr == _IOC_NR(HIDIOCGRAWNAME(0)) || nr == _IOC_NR(HIDIOCGRAWPHYS(0)) ||
        nr == _IOC_NR(HIDIOCGRAWUNIQ(0))) {
        const char *src = v->name;
        if (nr == _IOC_NR(HIDIOCGRAWPHYS(0))) src = v->phys;
        else if (nr == _IOC_NR(HIDIOCGRAWUNIQ(0))) src = v->uniq;
        size_t want = strlen(src) + 1;
        size_t cpy = len < want ? len : want;
        memcpy(arg, src, cpy);
        return (int)cpy;
    }
    /* Variable-size report transfers (kernel hidraw_rw_variable_size_ioctl). */
    {
        int is_get = -1, rtype = -1;
        if (masked == (unsigned long)HIDIOCGFEATURE(0)) { is_get = 1; rtype = 2; }
        else if (masked == (unsigned long)HIDIOCSFEATURE(0)) { is_get = 0; rtype = 2; }
        else if (masked == (unsigned long)HIDIOCGINPUT(0)) { is_get = 1; rtype = 0; }
        else if (masked == (unsigned long)HIDIOCSINPUT(0)) { is_get = 0; rtype = 0; }
        else if (masked == (unsigned long)HIDIOCGOUTPUT(0)) { is_get = 1; rtype = 1; }
        else if (masked == (unsigned long)HIDIOCSOUTPUT(0)) { is_get = 0; rtype = 1; }
        if (is_get < 0) { errno = EINVAL; return -1; }
        if (len < 1) { errno = EINVAL; return -1; }
        unsigned char *ubuf = (unsigned char *)arg;
        unsigned rnum = ubuf[0];
        if (!is_get && rtype == 1) {
            /* HIDIOCSOUTPUT: kernel tries the interrupt output report
             * first, which for UHID is a UHID_OUTPUT event. */
            return (int)hidraw_write(v, ubuf, len);
        }
        /* HIDIOCSINPUT and HIDIOCSFEATURE both go through SET_REPORT. */
        /* Kernel hidraw_get_report/hidraw_send_report: count < 2 or
         * count > HID_MAX_BUFFER_SIZE (16384) -> EINVAL. SET transfers
         * carry the full buffer including the report-number byte
         * (uhid_hid_set_report size/data semantics). */
        if (len < 2 || len > 16384) { errno = EINVAL; return -1; }
        char *data_hex = NULL;
        size_t data_len = 0;
        if (!is_get) {
            if (len > 4096) { errno = EINVAL; return -1; } /* __hid_hw_raw_request max_buffer_size */
            data_hex = (char *)malloc(len * 2 + 1);
            if (!data_hex) { errno = ENOMEM; return -1; }
            hex_encode(ubuf, len, data_hex);
            data_len = len;
        }
        char *req = (char *)malloc((data_len ? data_len * 2 : 0) + 512);
        if (!req) { free(data_hex); errno = ENOMEM; return -1; }
        snprintf(req, (data_len ? data_len * 2 : 0) + 512,
                 "{\"v\":1,\"id\":0,\"op\":\"feature\",\"handle_id\":%u,\"kind\":\"%s\",\"rnum\":%u,\"rtype\":%d,\"data_hex\":\"%s\"}",
                 (unsigned)v->handle_id, is_get ? "get" : "set", rnum, rtype,
                 data_hex ? data_hex : "");
        free(data_hex);
        json_value *reply = NULL;
        pthread_mutex_lock(&v->rpc_lock);
        uint32_t rid = ++v->next_id;
        int rc = vi_proto_rpc(v->control_fd, &rid, req, &reply, NULL);
        pthread_mutex_unlock(&v->rpc_lock);
        free(req);
        if (rc != 0) {
            if (rc == -ENODEV || rc == -EBADF) v->removed = 1;
            errno = -rc;
            return -1;
        }
        if (!is_get) {
            if (reply) json_free(reply);
            return (int)len;
        }
        const json_value *result = reply ? json_obj_get(reply, "result") : NULL;
        const json_value *hx = result ? json_obj_get(result, "data_hex") : NULL;
        if (!hx || hx->t != J_STR) {
            if (reply) json_free(reply);
            errno = EIO;
            return -1;
        }
        size_t avail = strlen(hx->s) / 2;
        size_t cpy = avail < len ? avail : len;
        for (size_t i = 0; i < cpy; i++) {
            char tmp[3] = {hx->s[2 * i], hx->s[2 * i + 1], 0};
            ubuf[i] = (unsigned char)strtol(tmp, NULL, 16);
        }
        json_free(reply);
        return (int)cpy;
    }
}

static int evdev_ioctl_inner(struct vfd *v, unsigned long req, void *arg, json_value *st) {
    size_t len = _IOC_SIZE(req);
    unsigned nr = _IOC_NR(req);
    if (_IOC_TYPE(req) != 'E') {
        errno = ENOTTY;
        return -1;
    }
    if (nr == _IOC_NR(EVIOCGVERSION)) {
        if (len < sizeof(int)) { errno = EINVAL; return -1; }
        *(int *)arg = EV_VERSION;
        return 0;
    }
    if (nr == _IOC_NR(EVIOCGID)) {
        if (len < sizeof(struct input_id)) { errno = EINVAL; return -1; }
        struct input_id *id = (struct input_id *)arg;
        id->bustype = v->bustype;
        id->vendor = v->vendor;
        id->product = v->product;
        id->version = v->version;
        return 0;
    }
    if (nr == _IOC_NR(EVIOCGNAME(0)) || nr == _IOC_NR(EVIOCGPHYS(0)) ||
        nr == _IOC_NR(EVIOCGUNIQ(0))) {
        if (len == 0) { errno = EINVAL; return -1; }
        const char *src = v->name;
        if (nr == _IOC_NR(EVIOCGPHYS(0))) src = v->phys;
        else if (nr == _IOC_NR(EVIOCGUNIQ(0))) src = v->uniq;
        size_t n = strlen(src);
        if (n >= len) n = len - 1;
        memcpy(arg, src, n);
        ((char *)arg)[n] = '\0';
        return (int)n + 1;
    }
    if (nr == _IOC_NR(EVIOCGPROP(0))) {
        if (len == 0) { errno = EINVAL; return -1; }
        memset(arg, 0, len);
        unsigned char *bits = (unsigned char *)arg;
        for (int i = 0; i < v->nprops; i++) {
            size_t byte = v->props[i] / 8;
            if (byte < len) bits[byte] |= (unsigned char)(1u << (v->props[i] % 8));
        }
        {
            size_t want = bits_to_longs_bytes(INPUT_PROP_MAX);
            return (int)(len < want ? len : want);
        }
    }
    if (nr == _IOC_NR(EVIOCGKEY(0))) {
        if (len == 0) { errno = EINVAL; return -1; }
        memset(arg, 0, len);
        unsigned char *bits = (unsigned char *)arg;
        /* Kernel evdev_handle_get_val: snapshot dev->key, then flush this
         * client's queued EV_KEY events. The wrapper already requested
         * the snapshot with prune_ev=EV_KEY (broker snapshots, then
         * prunes this handle's queue, matching the kernel order). */
        const json_value *result = json_obj_get(st, "result");
        const json_value *keys = result ? json_obj_get(result, "keys_down") : NULL;
        if (!keys || keys->t != J_ARR) { errno = EIO; return -1; }
        for (size_t i = 0; i < keys->n_items; i++) {
            int ok = 0;
            long long code = json_as_num(keys->items[i], &ok);
            if (ok && code >= 0) {
                size_t byte = (size_t)code / 8;
                if (byte < len) bits[byte] |= (unsigned char)(1u << (code % 8));
            }
        }
        /* Kernel EVIOCGKEY returns the bitmap size in bytes
         * (BITS_TO_LONGS(KEY_MAX) * sizeof(long)), not the user length. */
        {
            size_t want = bits_to_longs_bytes(KEY_MAX);
            return (int)(len < want ? len : want);
        }
    }
    if (nr >= _IOC_NR(EVIOCGABS(0)) && nr <= _IOC_NR(EVIOCGABS(MAX_ABS - 1)) &&
        len == sizeof(struct input_absinfo)) {
        int code = (int)(nr - _IOC_NR(EVIOCGABS(0)));
        if (v->nabs == 0) { errno = EINVAL; return -1; } /* kernel: !dev->absinfo */
        int i = abs_index(v, (uint16_t)code);
        if (i < 0) {
            /* Kernel: dev->absinfo exists for all codes when the device has
             * any ABS axis; unadvertised entries read back zeroed. */
            memset(arg, 0, sizeof(struct input_absinfo));
            return 0;
        }
        struct input_absinfo *ai = (struct input_absinfo *)arg;
        ai->minimum = v->abs[i].min;
        ai->maximum = v->abs[i].max;
        ai->fuzz = v->abs[i].fuzz;
        ai->flat = v->abs[i].flat;
        ai->resolution = v->abs[i].resolution;
        /* Kernel EVIOCGABS copies dev->absinfo[code]. The input core updates
         * absinfo[ABS_MT_SLOT].value when a slot change is flushed, but
         * never updates absinfo[other MT codes] from per-slot reports:
         * those stay at their initial values (per-slot state is available
         * only via EVIOCGMTSLOTS). Non-MT codes reflect current state. */
        if (code >= 0x2F && code <= 0x3D) {
            if (code == ABS_MT_SLOT) {
                const json_value *mt = json_obj_get(json_obj_get(st, "result"), "mt");
                const json_value *emitted = mt ? json_obj_get(mt, "emitted") : NULL;
                int ok = 0;
                long long ev_ = emitted ? json_as_num(emitted, &ok) : 0;
                if (!ok) { errno = EIO; return -1; }
                ai->value = (int)ev_;
            } else {
                ai->value = v->abs[i].initial;
            }
            return 0;
        }
        {
            const json_value *result = json_obj_get(st, "result");
            const json_value *absv = result ? json_obj_get(result, "abs_values") : NULL;
            int found = 0;
            if (absv && absv->t == J_ARR) {
                for (size_t k = 0; k < absv->n_items; k++) {
                    const json_value *pair = absv->items[k];
                    if (pair && pair->t == J_ARR && pair->n_items == 2) {
                        int ok1 = 0, ok2 = 0;
                        long long pc = json_as_num(pair->items[0], &ok1);
                        long long pv = json_as_num(pair->items[1], &ok2);
                        if (ok1 && ok2 && pc == code) { ai->value = (int)pv; found = 1; break; }
                    }
                }
            }
            if (!found) { errno = EIO; return -1; }
        }
        return 0;
    }
    if (nr == _IOC_NR(EVIOCGMTSLOTS(0))) {
        /* Kernel evdev_handle_mt_request: buf[0] = ABS code to query (must
         * be an MT value, ABS_MT_POSITION_X..ABS_MT_TOOL_Y), buf[1..]
         * receives per-slot values from the input-mt slot state. No queue
         * flushing is performed for this request. */
        if (len < 4) { errno = EINVAL; return -1; }
        int *buf = (int *)arg;
        int code = buf[0];
        if (code < 0x30 || code > 0x3D) { errno = EINVAL; return -1; }
        int max_slots = (int)((len - 4) / 4);
        const json_value *result = json_obj_get(st, "result");
        const json_value *mt = result ? json_obj_get(result, "mt") : NULL;
        const json_value *slots = mt ? json_obj_get(mt, "slots") : NULL;
        if (!slots || slots->t != J_ARR || slots->n_items == 0) {
            errno = EINVAL;
            return -1;
        }
        int n = (int)slots->n_items < max_slots ? (int)slots->n_items : max_slots;
        if (n < 0) n = 0;
        for (int i = 0; i < n; i++) {
            int val = (code == ABS_MT_TRACKING_ID) ? -1 : 0;
            const json_value *slot = slots->items[i];
            if (slot && slot->t == J_ARR) {
                for (size_t k = 0; k < slot->n_items; k++) {
                    const json_value *pair = slot->items[k];
                    if (pair && pair->t == J_ARR && pair->n_items == 2) {
                        int ok1 = 0, ok2 = 0;
                        long long pc = json_as_num(pair->items[0], &ok1);
                        long long pv = json_as_num(pair->items[1], &ok2);
                        if (ok1 && ok2 && pc == code) { val = (int)pv; break; }
                    }
                }
            }
            buf[1 + i] = val;
        }
        return 0;
    }
    if (nr >= _IOC_NR(EVIOCGBIT(0, 0)) && nr <= _IOC_NR(EVIOCGBIT(0x1f, 0))) {
        if (len == 0) { errno = EINVAL; return -1; }
        int ev = (int)(nr - _IOC_NR(EVIOCGBIT(0, 0)));
        memset(arg, 0, len);
        unsigned char *bits = (unsigned char *)arg;
        if (ev == EV_SYN) {
            vi_set_bit(bits, len, EV_SYN);
            if (v->nkeys) vi_set_bit(bits, len, EV_KEY);
            if (v->nrel) vi_set_bit(bits, len, EV_REL);
            if (v->nabs) vi_set_bit(bits, len, EV_ABS);
            if (v->nmsc) vi_set_bit(bits, len, EV_MSC);
            for (int i = 0; i < v->nff; i++) if (v->ff[i] == FF_RUMBLE) { vi_set_bit(bits, len, EV_FF); break; }
        } else if (ev == EV_KEY) {
            for (int i = 0; i < v->nkeys; i++) vi_set_bit(bits, len, v->keys[i]);
        } else if (ev == EV_REL) {
            for (int i = 0; i < v->nrel; i++) vi_set_bit(bits, len, v->rel[i]);
        } else if (ev == EV_ABS) {
            for (int i = 0; i < v->nabs; i++) vi_set_bit(bits, len, v->abs[i].code);
        } else if (ev == EV_MSC) {
            for (int i = 0; i < v->nmsc; i++) vi_set_bit(bits, len, v->msc[i]);
        } else if (ev == EV_FF) {
            for (int i = 0; i < v->nff; i++) vi_set_bit(bits, len, v->ff[i]);
        } else if (ev == EV_LED || ev == EV_SND || ev == EV_SW) {
            /* No LED/SND/SW state is modelled; bitmap stays zeroed. */
        } else {
            errno = EINVAL;
            return -1;
        }
        {
            unsigned int maxbit;
            switch (ev) {
            case 0: maxbit = EV_MAX; break;
            case EV_KEY: maxbit = KEY_MAX; break;
            case EV_REL: maxbit = REL_MAX; break;
            case EV_ABS: maxbit = ABS_MAX; break;
            case EV_MSC: maxbit = MSC_MAX; break;
            case EV_LED: maxbit = LED_MAX; break;
            case EV_SND: maxbit = SND_MAX; break;
            case EV_FF: maxbit = FF_MAX; break;
            case EV_SW: maxbit = SW_MAX; break;
            default: maxbit = EV_MAX; break;
            }
            size_t want = bits_to_longs_bytes(maxbit);
            return (int)(len < want ? len : want);
        }
    }
    if (nr == _IOC_NR(EVIOCGEFFECTS)) {
        if (len < sizeof(int)) { errno = EINVAL; return -1; }
        *(int *)arg = (int)v->ff_effects_max;
        return 0;
    }
    if (req == EVIOCSFF) {
        struct ff_effect *fx = (struct ff_effect *)arg;
        if (fx->type != FF_RUMBLE) { errno = EINVAL; return -1; }
        char reqj[1024];
        snprintf(reqj, sizeof(reqj),
                 "{\"v\":1,\"id\":0,\"op\":\"ff_upload\",\"handle_id\":%u,"
                 "\"effect\":{\"id\":%d,\"type\":\"rumble\",\"strong\":%u,"
                 "\"weak\":%u,\"length_ms\":%u,\"delay_ms\":%u}}",
                 (unsigned)v->handle_id, fx->id,
                 /* length 0 means "play until stopped" (ff-memless): keep magnitudes */
                 (unsigned)fx->u.rumble.strong_magnitude,
                 (unsigned)fx->u.rumble.weak_magnitude,
                 (unsigned)fx->replay.length, (unsigned)fx->replay.delay);
        json_value *reply = NULL;
        pthread_mutex_lock(&v->rpc_lock);
        uint32_t id = ++v->next_id;
        int rc = vi_proto_rpc(v->control_fd, &id, reqj, &reply, NULL);
        pthread_mutex_unlock(&v->rpc_lock);
        if (rc != 0) { if (reply) json_free(reply); errno = -rc; return -1; }
        int ok = 0;
        long long eid = json_as_num(json_obj_get(json_obj_get(reply, "result"), "effect_id"), &ok);
        json_free(reply);
        if (!ok) { errno = EPROTO; return -1; }
        fx->id = (int)eid;
        return 0;
    }
    if (req == EVIOCRMFF) {
        int eid = (int)(intptr_t)arg;
        char reqj[256];
        snprintf(reqj, sizeof(reqj),
                 "{\"v\":1,\"id\":0,\"op\":\"ff_erase\",\"handle_id\":%u,\"effect_id\":%d}",
                 (unsigned)v->handle_id, eid);
        json_value *reply = NULL;
        pthread_mutex_lock(&v->rpc_lock);
        uint32_t id = ++v->next_id;
        int rc = vi_proto_rpc(v->control_fd, &id, reqj, &reply, NULL);
        pthread_mutex_unlock(&v->rpc_lock);
        if (reply) json_free(reply);
        if (rc != 0) { errno = -rc; return -1; }
        return 0;
    }
    if (_IOC_DIR(req) == _IOC_READ && nr >= 0x19 && nr <= 0x1f) {
        if (len == 0) { errno = EINVAL; return -1; }
        memset(arg, 0, len);
        return (int)len;
    }
    errno = ENOTTY;
    return -1;
}

/* Public evdev ioctl entry: kernel evdev_ioctl_handler gate (ENODEV once
 * gone) plus exactly one broker state snapshot per call, shared by the
 * state-query handlers. EVIOCGKEY additionally requests queue pruning. */
static int evdev_ioctl(struct vfd *v, unsigned long req, void *arg) {
    if (v->removed) { errno = ENODEV; return -1; }
    int prune = (_IOC_NR(req) == _IOC_NR(EVIOCGKEY(0))) ? (int)EV_KEY : -1;
    int gone = 0;
    json_value *st = query_broker_state_ex(v, prune, &gone);
    if (gone) { errno = ENODEV; return -1; }
    if (!st) { errno = EIO; return -1; }
    int rc = evdev_ioctl_inner(v, req, arg, st);
    json_free(st);
    return rc;
}

static int joydev_ioctl(struct vfd *v, unsigned long req, void *arg) {
    size_t len = _IOC_SIZE(req);
    unsigned nr = _IOC_NR(req);
    if (_IOC_TYPE(req) != 'j') {
        errno = ENOTTY;
        return -1;
    }
    if (nr == _IOC_NR(JSIOCGVERSION)) {
        if (len < sizeof(int)) { errno = EINVAL; return -1; }
        *(int *)arg = 0x020100;
        return 0;
    }
    if (nr == _IOC_NR(JSIOCGAXES)) {
        if (len < 1) { errno = EINVAL; return -1; }
        *(uint8_t *)arg = (uint8_t)v->njoya;
        return 0;
    }
    if (nr == _IOC_NR(JSIOCGBUTTONS)) {
        if (len < 1) { errno = EINVAL; return -1; }
        *(uint8_t *)arg = (uint8_t)v->njoyb;
        return 0;
    }
    if (nr == _IOC_NR(JSIOCGNAME(0))) {
        if (len == 0) { errno = EINVAL; return -1; }
        size_t n = strlen(v->name);
        if (n >= len) n = len - 1;
        memcpy(arg, v->name, n);
        ((char *)arg)[n] = '\0';
        return (int)n + 1;
    }
    if (nr == _IOC_NR(JSIOCGAXMAP)) {
        size_t n = (size_t)v->njoya;
        if (len < n) n = len;
        uint8_t *map = (uint8_t *)arg;
        for (size_t i = 0; i < n; i++) {
            int idx = (i < (size_t)v->nabs) ? (int)i : 0;
            map[i] = (uint8_t)v->abs[idx].code;
        }
        return (int)n;
    }
    if (nr == _IOC_NR(JSIOCGBTNMAP)) {
        size_t n = (size_t)v->njoyb;
        if (len < n * sizeof(uint16_t)) n = len / sizeof(uint16_t);
        uint16_t *map = (uint16_t *)arg;
        for (size_t i = 0; i < n; i++)
            map[i] = (i < (size_t)v->nkeys) ? v->keys[i] : 0;
        return (int)(n * sizeof(uint16_t));
    }
    errno = ENOTTY;
    return -1;
}

static int uinput_ioctl(struct vfd *v, unsigned long req, void *arg);

/* P5 stage 2: detect the persistent device kind from the actual uinput
 * capabilities advertised by the producer (NOT from the name).  Returns the
 * canonical profile name, or NULL when the device is not one of the
 * persistent kinds (gamepad / joystick / FF devices stay dynamic).
 *
 * A device is treated as a gamepad (never a persistent mouse) when it
 * advertises EV_FF, gamepad/joystick buttons (BTN_TRIGGER..BTN_THUMBR,
 * BTN_0..BTN_9), or gamepad-specific ABS axes (ABS_Z/RX/RY/RZ/THROTTLE/
 * RUDDER/WHEEL/GAS/BRAKE/HAT*).  This prevents a general gamepad that has
 * ABS_X/ABS_Y from being misclassified as an absolute mouse. */
static const char *detect_persist_profile(const struct vfd *v, int *kind_out) {
    int has_gamepad_btn = 0, has_gamepad_abs = 0;
    int has_mouse_btn = 0, has_rel_xy = 0, has_abs_xy = 0, has_key_lt256 = 0;
    for (int i = 0; i < v->nkeys; i++) {
        int c = v->keys[i];
        if ((c >= 0x100 && c <= 0x10f) || (c >= 0x120 && c <= 0x13f)) has_gamepad_btn = 1;
        if (c >= 0x110 && c <= 0x114) has_mouse_btn = 1; /* BTN_LEFT..BTN_EXTRA */
        if (c < 256) has_key_lt256 = 1;
    }
    for (int i = 0; i < v->nabs; i++) {
        int c = v->abs[i].code;
        if (c == 0 || c == 1) has_abs_xy = 1;
        else if ((c >= 0x02 && c <= 0x0a) || (c >= 0x10 && c <= 0x17)) has_gamepad_abs = 1;
    }
    for (int i = 0; i < v->nrel; i++) {
        int c = v->rel[i];
        if (c == 0 || c == 1) has_rel_xy = 1;
    }
    /* Gamepad / joystick / FF -> stay dynamic (never a persistent mouse).
     * A full keyboard advertises KEY_RANGES 1..766, which *includes* the
     * gamepad button codes (0x100..0x10f, 0x120..0x13f).  Such a device also
     * has letter keys (< 256) and no gamepad ABS axes, so it is a keyboard,
     * not a gamepad.  Only treat gamepad buttons as decisive when the device
     * has no keyboard keys at all (a pure button pad). */
    /* CLOUD-3: an Xbox360-compatible pad (045e:028e) attaches to the
     * persistent gamepad slot 0 when that device has been created in the
     * broker; write_uinput falls back to a dynamic device on ENOENT. */
    if (v->vendor == 0x045e && v->product == 0x028e && has_gamepad_btn && has_gamepad_abs) {
        *kind_out = 1;
        return "vinput-gamepad0-v1";
    }
    if (v->nff > 0 || has_gamepad_abs || (has_gamepad_btn && !has_key_lt256)) return NULL;
    if (has_mouse_btn) {
        if (has_rel_xy) { *kind_out = 3; return "vinput-mouse-rel-v1"; }
        if (has_abs_xy) { *kind_out = 4; return "vinput-mouse-abs-v1"; }
    }
    if (has_key_lt256) { *kind_out = 2; return "vinput-keyboard-v1"; }
    return NULL;
}

/* Emit a descriptor JSON object (fields only) from the builder state. */
static void build_desc_obj(json_buf *b, const struct vfd *v, int kind, int include_uinput) {
    JB(b, "{");
    if (include_uinput) JB(b, "\"uinput\":true,");
    JB(b, "\"kind\":"); jb_num(b, kind);
    JB(b, ",\"name\":"); jb_str(b, v->name);
    JB(b, ",\"bustype\":"); jb_num(b, v->bustype);
    JB(b, ",\"vendor\":"); jb_num(b, v->vendor);
    JB(b, ",\"product\":"); jb_num(b, v->product);
    JB(b, ",\"version\":"); jb_num(b, v->version);
    if (v->phys[0]) { JB(b, ",\"phys\":"); jb_str(b, v->phys); }
    JB(b, ",\"keys\":[");
    for (int i = 0; i < v->nkeys; i++) { if (i) jb_char(b, ','); jb_num(b, v->keys[i]); }
    JB(b, "],\"abs\":[");
    for (int i = 0; i < v->nabs; i++) {
        if (i) jb_char(b, ',');
        JB(b, "{\"code\":"); jb_num(b, v->abs[i].code);
        JB(b, ",\"min\":"); jb_num(b, v->abs[i].min);
        JB(b, ",\"max\":"); jb_num(b, v->abs[i].max);
        JB(b, ",\"fuzz\":"); jb_num(b, v->abs[i].fuzz);
        JB(b, ",\"flat\":"); jb_num(b, v->abs[i].flat);
        JB(b, ",\"resolution\":"); jb_num(b, v->abs[i].resolution);
        JB(b, ",\"initial\":"); jb_num(b, v->abs[i].initial);
        jb_char(b, '}');
    }
    JB(b, "],\"rel\":[");
    for (int i = 0; i < v->nrel; i++) { if (i) jb_char(b, ','); jb_num(b, v->rel[i]); }
    JB(b, "],\"msc\":[");
    for (int i = 0; i < v->nmsc; i++) { if (i) jb_char(b, ','); jb_num(b, v->msc[i]); }
    JB(b, "],\"props\":[");
    for (int i = 0; i < v->nprops; i++) { if (i) jb_char(b, ','); jb_num(b, v->props[i]); }
    JB(b, "],\"ff\":[");
    for (int i = 0; i < v->nff; i++) { if (i) jb_char(b, ','); jb_num(b, v->ff[i]); }
    JB(b, "],\"joy_buttons\":[],\"joy_axes\":[],\"ff_effects_max\":");
    jb_num(b, v->ff_effects_max);
    JB(b, "}");
}

/* ---- write (uinput) ---- */

static ssize_t write_uinput(struct vfd *v, const void *buf, size_t count) {
    if (!v->created) {
        errno = EINVAL;
        return -1;
    }
    size_t rec = sizeof(struct input_event);
    if (count % rec != 0) {
        errno = EINVAL;
        return -1;
    }
    size_t total = count / rec;
    const struct input_event *ev = (const struct input_event *)buf;
    for (size_t i = 0; i < total; i++) {
        if (ev[i].type == EV_FF) {
            errno = EINVAL;
            return -1;
        }
        if (v->pending_count >= 64) {
            errno = ENOSPC;
            return -1;
        }
        v->pending[v->pending_count++] = ev[i];
        if (ev[i].type == EV_SYN && ev[i].code == SYN_REPORT) {
            json_buf b;
            jb_init(&b);
            JB(&b, "{\"v\":1,\"id\":0,\"op\":\"submit\",\"device_id\":");
            jb_num(&b, v->device_id);
            JB(&b, ",\"events\":[");
            int first = 1;
            for (int j = 0; j < v->pending_count; j++) {
                if (v->pending[j].type == EV_SYN) continue;
                if (!first) jb_char(&b, ',');
                first = 0;
                jb_char(&b, '[');
                jb_num(&b, v->pending[j].type);
                jb_char(&b, ',');
                jb_num(&b, v->pending[j].code);
                jb_char(&b, ',');
                jb_num(&b, v->pending[j].value);
                jb_char(&b, ']');
            }
            JB(&b, "]}");
            json_value *reply = NULL;
            uint32_t id = 1;
            pthread_mutex_lock(&v->rpc_lock);
            int rc = vi_proto_rpc(v->control_fd, &id, b.data, &reply, NULL);
            pthread_mutex_unlock(&v->rpc_lock);
            jb_free(&b);
            if (reply) json_free(reply);
            v->pending_count = 0;
            if (rc != 0) {
                errno = -rc;
                return -1;
            }
        }
    }
    return (ssize_t)count;
}

/* ---- close / dup / fcntl ---- */

static void vfd_release(struct vfd *v) {
    if (!v) return;
    if (--v->refcount > 0) return;
    if (v->control_fd >= 0) {
        if (v->kind == KIND_UHID) {
            char req[96];
            snprintf(req, sizeof(req),
                     "{\"v\":1,\"id\":0,\"op\":\"uhid_close\",\"session_id\":%u}",
                     (unsigned)v->handle_id);
            json_value *reply = NULL;
            uint32_t id = 1;
            pthread_mutex_lock(&v->rpc_lock);
            vi_proto_rpc(v->control_fd, &id, req, &reply, NULL);
            pthread_mutex_unlock(&v->rpc_lock);
            if (reply) json_free(reply);
        } else if (v->kind == KIND_UINPUT) {
            if (v->created && v->persistent) {
                char req[128];
                snprintf(req, sizeof(req),
                         "{\"v\":1,\"id\":0,\"op\":\"persist_detach\",\"profile\":\"%s\"}",
                         v->persist_profile);
                json_value *reply = NULL;
                uint32_t id = 1;
                pthread_mutex_lock(&v->rpc_lock);
                vi_proto_rpc(v->control_fd, &id, req, &reply, NULL);
                pthread_mutex_unlock(&v->rpc_lock);
                if (reply) json_free(reply);
            } else if (v->created) {
                char req[128];
                snprintf(req, sizeof(req),
                         "{\"v\":1,\"id\":0,\"op\":\"destroy\",\"device_id\":%u}",
                         (unsigned)v->device_id);
                json_value *reply = NULL;
                uint32_t id = 1;
                pthread_mutex_lock(&v->rpc_lock);
                vi_proto_rpc(v->control_fd, &id, req, &reply, NULL);
                pthread_mutex_unlock(&v->rpc_lock);
                if (reply) json_free(reply);
            }
        } else {
            char req[128];
            snprintf(req, sizeof(req), "{\"v\":1,\"id\":0,\"op\":\"close\",\"handle_id\":%u}",
                     (unsigned)v->handle_id);
            json_value *reply = NULL;
            uint32_t id = 1;
            pthread_mutex_lock(&v->rpc_lock);
            vi_proto_rpc(v->control_fd, &id, req, &reply, NULL);
            pthread_mutex_unlock(&v->rpc_lock);
            if (reply) json_free(reply);
        }
        close(v->control_fd);
    }
    /* data_fd is per-virtual-fd and closed by close()/dup2()/dup3() via
     * g_real_fd; only the shared control/token fds are released here. */
    if (v->token_fd >= 0) close(v->token_fd);
    pthread_mutex_destroy(&v->rpc_lock);
    free(v->rdesc);
    free(v);
}

/* ---- /dev/input directory listing ---- */

static char *vnorm(const char *path);

#define VI_DIR_MAGIC 0x44495256u

struct vi_dir {
    uint32_t magic;
    struct dirent *ents;
    size_t n;
    size_t pos;
};

static int vi_dir_fill(struct vi_dir *d) {
    DIR *r = real_opendir ? real_opendir("/dev/input") : NULL;
    if (r) {
        struct dirent *e;
        while ((e = real_readdir(r)) != NULL) {
            struct dirent *n = (struct dirent *)realloc(d->ents, (d->n + 1) * sizeof(*n));
            if (!n) break;
            d->ents = n;
            d->ents[d->n++] = *e;
        }
        real_closedir(r);
    }
    /* Append virtual event/js nodes from the daemon registry. */
    const char *sock = g_socket[0] ? g_socket : NULL;
    if (sock) {
        int fd = -1;
        if (vi_proto_connect(sock, 1000, "admin", &fd) == 0) {
            json_value *reply = NULL;
            uint32_t id = 1;
            if (vi_proto_rpc(fd, &id, "{\"v\":1,\"id\":0,\"op\":\"list\"}", &reply, NULL) == 0) {
                const json_value *devices = json_obj_get(json_obj_get(reply, "result"), "devices");
                if (devices && devices->t == J_ARR) {
                    for (size_t i = 0; i < devices->n_items; i++) {
                        const json_value *dev = devices->items[i];
                        const char *nodes[2];
                        int nn = 0;
                        const json_value *x = json_obj_get(dev, "event_node");
                        if (x && x->t == J_STR) nodes[nn++] = x->s;
                        x = json_obj_get(dev, "js_node");
                        if (x && x->t == J_STR) nodes[nn++] = x->s;
                        for (int k = 0; k < nn; k++) {
                            const char *base = strrchr(nodes[k], '/');
                            base = base ? base + 1 : nodes[k];
                            struct dirent *n = (struct dirent *)realloc(d->ents, (d->n + 1) * sizeof(*n));
                            if (!n) break;
                            d->ents = n;
                            memset(&d->ents[d->n], 0, sizeof(struct dirent));
                            snprintf(d->ents[d->n].d_name, sizeof(d->ents[d->n].d_name), "%s", base);
                            d->ents[d->n].d_type = DT_CHR;
                            d->n++;
                        }
                    }
                }
            }
            json_free(reply);
            /* Also advertise the persistent gamepad slot0 under its
             * event<N> alias so SDL evdev enumeration finds it. */
            uint32_t id2 = 1;
            if (vi_proto_rpc(fd, &id2, "{\"v\":1,\"id\":0,\"op\":\"persist_list\"}", &reply, NULL) == 0 && reply) {
                const json_value *pdevs = json_obj_get(json_obj_get(reply, "result"), "devices");
                if (pdevs && pdevs->t == J_ARR) {
                    for (size_t i = 0; i < pdevs->n_items; i++) {
                        const json_value *dev = pdevs->items[i];
                        int okk = 0;
                        long long kind = json_as_num(json_obj_get(dev, "kind"), &okk);
                        if (okk && kind == 1) {
                            struct dirent *n = (struct dirent *)realloc(d->ents, (d->n + 1) * sizeof(*n));
                            if (n) {
                                d->ents = n;
                                memset(&d->ents[d->n], 0, sizeof(struct dirent));
                                snprintf(d->ents[d->n].d_name, sizeof(d->ents[d->n].d_name), "%s", "event200006");
                                d->ents[d->n].d_type = DT_CHR;
                                d->n++;
                            }
                            break;
                        }
                    }
                }
                json_free(reply);
            }
            close(fd);
        }
    }
    return 0;
}

DIR *opendir(const char *path) {
    ensure_init();
    if (g_mode == 1 && path[0] == '/') {
        char *n = vnorm(path);
        int is_dir = n && strcmp(n, "/dev/input") == 0;
        free(n);
        if (is_dir) {
            struct vi_dir *d = (struct vi_dir *)calloc(1, sizeof(*d));
            if (!d) {
                errno = ENOMEM;
                return NULL;
            }
            d->magic = VI_DIR_MAGIC;
            vi_dir_fill(d);
            return (DIR *)d;
        }
    }
    return real_opendir(path);
}

struct dirent *readdir(DIR *dirp) {
    ensure_init();
    if (*(uint32_t *)dirp == VI_DIR_MAGIC) {
        struct vi_dir *d = (struct vi_dir *)dirp;
        if (d->pos >= d->n) return NULL;
        return &d->ents[d->pos++];
    }
    return real_readdir(dirp);
}

struct dirent64 *readdir64(DIR *dirp) { return (struct dirent64 *)readdir(dirp); }

int closedir(DIR *dirp) {
    ensure_init();
    if (*(uint32_t *)dirp == VI_DIR_MAGIC) {
        struct vi_dir *d = (struct vi_dir *)dirp;
        free(d->ents);
        free(d);
        return 0;
    }
    return real_closedir(dirp);
}

static int vi_filter_none(const struct dirent *e) {
    (void)e;
    return 1;
}

int scandir(const char *path, struct dirent ***namelist,
            int (*filter)(const struct dirent *),
            int (*compar)(const struct dirent **, const struct dirent **)) {
    ensure_init();
    char *n = (g_mode == 1 && path[0] == '/') ? vnorm(path) : NULL;
    int is_dir = n && strcmp(n, "/dev/input") == 0;
    free(n); /* always release the normalized copy (leak fix) */
    if (is_dir) {
        struct vi_dir d;
        memset(&d, 0, sizeof(d));
        d.magic = VI_DIR_MAGIC;
        vi_dir_fill(&d);
        if (!filter) filter = vi_filter_none;
        if (!compar) compar = alphasort;
        struct dirent **out = (struct dirent **)calloc(d.n + 1, sizeof(*out));
        if (!out) {
            free(d.ents);
            errno = ENOMEM;
            return -1;
        }
        size_t m = 0;
        for (size_t i = 0; i < d.n; i++) {
            if (!filter(&d.ents[i])) continue;
            struct dirent *copy = (struct dirent *)malloc(sizeof(*copy));
            if (!copy) break;
            *copy = d.ents[i];
            out[m++] = copy;
        }
        free(d.ents);
        qsort(out, m, sizeof(*out), (int (*)(const void *, const void *))compar);
        out[m] = NULL;
        *namelist = out;
        return (int)m;
    }
    return real_scandir(path, namelist, filter, compar);
}

/* ---- inotify on /dev/input ---- */

/* Virtual watch descriptor: a high value that cannot collide with the real
 * inotify wd space (small positive integers). */
#define VIRTUAL_INOTIFY_WD 0x40000000

struct vi_inotify {
    int fd;
    int read_fd;
    int write_fd;
    int real_fd;
    int control;
    int watch;
    uint32_t mask;
    int active;
    pthread_t thread;
    struct vi_inotify *next;
};

static struct vi_inotify *g_inotifs;
static pthread_mutex_t g_inotify_lock = PTHREAD_MUTEX_INITIALIZER;

static void inotify_forward_real(struct vi_inotify *in) {
    char buf[65536];
    ssize_t n = read(in->real_fd, buf, sizeof(buf));
    if (n > 0 && in->active) {
        ssize_t w = write(in->write_fd, buf, (size_t)n);
        (void)w;
    }
}

static void inotify_forward_virtual(struct vi_inotify *in) {
    char buf[65536];
    ssize_t n = recv(in->watch, buf, sizeof(buf) - 1, 0);
    if (n <= 0) return;
    buf[n] = '\0';
    json_value *event = NULL;
    if (json_parse(buf, (size_t)n, &event) != 0) return;
    const char *kind = json_as_str(json_obj_get(event, "event"));
    const json_value *desc = json_obj_get(event, "descriptor");
    const char *node = NULL;
    if (desc) {
        const json_value *x = json_obj_get(desc, "event_node");
        if (x && x->t == J_STR) node = x->s;
    }
    if (node) {
        const char *base = strrchr(node, '/');
        base = base ? base + 1 : node;
        struct inotify_event ev;
        memset(&ev, 0, sizeof(ev));
        ev.wd = VIRTUAL_INOTIFY_WD;
        ev.mask = (kind && strcmp(kind, "remove") == 0) ? IN_DELETE : IN_CREATE;
        ev.len = (uint16_t)(strlen(base) + 1);
        char record[sizeof(ev) + NAME_MAX + 1];
        memcpy(record, &ev, sizeof(ev));
        memcpy(record + sizeof(ev), base, ev.len);
        if (in->active) {
            ssize_t w = write(in->write_fd, record, sizeof(ev) + ev.len);
            (void)w;
        }
    }
    json_free(event);
}

static void *inotify_thread(void *arg) {
    struct vi_inotify *in = (struct vi_inotify *)arg;
    while (in->active) {
        struct pollfd pfd[2];
        int n = 0;
        if (in->real_fd >= 0) {
            pfd[n].fd = in->real_fd;
            pfd[n].events = POLLIN;
            n++;
        }
        if (in->watch >= 0) {
            pfd[n].fd = in->watch;
            pfd[n].events = POLLIN;
            n++;
        }
        if (n == 0) break;
        int rc = poll(pfd, (nfds_t)n, 200);
        if (rc <= 0) continue;
        for (int i = 0; i < n; i++) {
            if (!(pfd[i].revents & POLLIN)) continue;
            if (pfd[i].fd == in->real_fd) inotify_forward_real(in);
            else inotify_forward_virtual(in);
        }
    }
    return NULL;
}

static struct vi_inotify *inotify_find(int fd) {
    for (struct vi_inotify *p = g_inotifs; p; p = p->next)
        if (p->fd == fd) return p;
    return NULL;
}

static void inotify_destroy(struct vi_inotify *in) {
    if (!in) return;
    in->active = 0;
    struct vi_inotify **pp = &g_inotifs;
    while (*pp && *pp != in) pp = &(*pp)->next;
    if (*pp) *pp = in->next;
    in->fd = -1;
    if (in->watch >= 0) shutdown(in->watch, SHUT_RDWR);
    if (in->control >= 0) real_close(in->control);
    if (in->watch >= 0) real_close(in->watch);
    if (in->real_fd >= 0) real_close(in->real_fd);
    if (in->write_fd >= 0) real_close(in->write_fd);
    if (in->read_fd >= 0) real_close(in->read_fd);
    if (in->thread) pthread_join(in->thread, NULL);
    free(in);
}

int inotify_init1(int flags) {
    ensure_init();
    if (g_mode != 1)
        return real_inotify_init1 ? real_inotify_init1(flags) : -1;
    int fds[2];
    if (pipe2(fds, O_CLOEXEC) != 0) return -1;
    if (flags & IN_NONBLOCK) {
        int fl = fcntl(fds[0], F_GETFL);
        if (fl >= 0) fcntl(fds[0], F_SETFL, fl | O_NONBLOCK);
    }
    struct vi_inotify *in = (struct vi_inotify *)calloc(1, sizeof(*in));
    if (!in) {
        close(fds[0]);
        close(fds[1]);
        errno = ENOMEM;
        return -1;
    }
    in->fd = fds[0];
    in->read_fd = fds[0];
    in->write_fd = fds[1];
    in->real_fd = real_inotify_init1 ? real_inotify_init1(0) : -1;
    in->control = -1;
    in->watch = -1;
    in->active = 1;
    pthread_mutex_lock(&g_inotify_lock);
    in->next = g_inotifs;
    g_inotifs = in;
    pthread_mutex_unlock(&g_inotify_lock);
    if (pthread_create(&in->thread, NULL, inotify_thread, in) != 0)
        in->thread = 0;
    return fds[0];
}

int inotify_add_watch(int fd, const char *path, uint32_t mask) {
    ensure_init();
    if (g_mode != 1)
        return real_inotify_add_watch ? real_inotify_add_watch(fd, path, mask) : -1;
    pthread_mutex_lock(&g_inotify_lock);
    struct vi_inotify *in = inotify_find(fd);
    pthread_mutex_unlock(&g_inotify_lock);
    if (!in || !path || strcmp(path, "/dev/input") != 0) {
        if (in && in->real_fd >= 0)
            return real_inotify_add_watch(in->real_fd, path, mask);
        return real_inotify_add_watch ? real_inotify_add_watch(fd, path, mask) : -1;
    }
    if (in->watch >= 0) return VIRTUAL_INOTIFY_WD;
    int control = -1;
    if (vi_proto_connect(g_socket, 1000, "monitor", &control) != 0) return -1;
    json_value *reply = NULL;
    int watch = -1;
    uint32_t id = 1;
    if (vi_proto_rpc(control, &id, "{\"v\":1,\"id\":0,\"op\":\"watch\"}", &reply, &watch) != 0) {
        close(control);
        return -1;
    }
    json_free(reply);
    in->control = control;
    in->watch = watch;
    in->mask = mask;
    return VIRTUAL_INOTIFY_WD;
}

int inotify_rm_watch(int fd, int wd) {
    ensure_init();
    if (g_mode != 1)
        return real_inotify_rm_watch ? real_inotify_rm_watch(fd, wd) : -1;
    pthread_mutex_lock(&g_inotify_lock);
    struct vi_inotify *in = inotify_find(fd);
    pthread_mutex_unlock(&g_inotify_lock);
    if (!in) return real_inotify_rm_watch ? real_inotify_rm_watch(fd, wd) : -1;
    if (wd == VIRTUAL_INOTIFY_WD) {
        /* Remove only the virtual watch; the public FD stays open. */
        if (in->watch >= 0) {
            shutdown(in->watch, SHUT_RDWR);
            real_close(in->watch);
            in->watch = -1;
        }
        if (in->control >= 0) {
            real_close(in->control);
            in->control = -1;
        }
        return 0;
    }
    return real_inotify_rm_watch ? real_inotify_rm_watch(in->real_fd, wd) : -1;
}

/* ---- public hooks ---- */

int open(const char *path, int flags, ...) {
    ensure_init();
    mode_t mode = 0;
    if (flags & O_CREAT) {
        va_list ap;
        va_start(ap, flags);
        mode = (mode_t)va_arg(ap, int);
        va_end(ap);
    }
    if (g_mode == 1) {
        if (strcmp(path, "/dev/uhid") == 0) return virtual_open(path, flags, mode);
        int is_uinput, is_joy;
        uint32_t devid;
        if (classify(path, &is_uinput, &is_joy, &devid) || classify_hidraw(path, NULL)) {
            return virtual_open(path, flags, mode);
        }
        if (g_deny_real && is_real_input_path(path)) {
            errno = EACCES;
            return -1;
        }
    }
    if (flags & O_CREAT) return real_open(path, flags, mode);
    return real_open(path, flags);
}

int open64(const char *path, int flags, ...) {
    ensure_init();
    mode_t mode = 0;
    if (flags & O_CREAT) {
        va_list ap;
        va_start(ap, flags);
        mode = (mode_t)va_arg(ap, int);
        va_end(ap);
    }
    if (g_mode == 1) {
        if (strcmp(path, "/dev/uhid") == 0) return virtual_open(path, flags, mode);
        int is_uinput, is_joy;
        uint32_t devid;
        if (classify(path, &is_uinput, &is_joy, &devid) || classify_hidraw(path, NULL)) {
            return virtual_open(path, flags, mode);
        }
        if (g_deny_real && is_real_input_path(path)) {
            errno = EACCES;
            return -1;
        }
    }
    if (flags & O_CREAT) return real_open64(path, flags, mode);
    return real_open64(path, flags);
}

int openat(int dirfd, const char *path, int flags, ...) {
    ensure_init();
    mode_t mode = 0;
    if (flags & O_CREAT) {
        va_list ap;
        va_start(ap, flags);
        mode = (mode_t)va_arg(ap, int);
        va_end(ap);
    }
    if (g_mode == 1 && path[0] == '/') {
        if (strcmp(path, "/dev/uhid") == 0) return virtual_open(path, flags, mode);
        int is_uinput, is_joy;
        uint32_t devid;
        if (classify(path, &is_uinput, &is_joy, &devid) || classify_hidraw(path, NULL)) {
            return virtual_open(path, flags, mode);
        }
        if (g_deny_real && is_real_input_path(path)) {
            errno = EACCES;
            return -1;
        }
    }
    if (flags & O_CREAT) return real_openat(dirfd, path, flags, mode);
    return real_openat(dirfd, path, flags);
}

int openat64(int dirfd, const char *path, int flags, ...) {
    ensure_init();
    mode_t mode = 0;
    if (flags & O_CREAT) {
        va_list ap;
        va_start(ap, flags);
        mode = (mode_t)va_arg(ap, int);
        va_end(ap);
    }
    if (g_mode == 1 && path[0] == '/') {
        int is_uinput, is_joy;
        uint32_t devid;
        if (strcmp(path, "/dev/uhid") == 0) return virtual_open(path, flags, mode);
        if (classify(path, &is_uinput, &is_joy, &devid) || classify_hidraw(path, NULL)) {
            return virtual_open(path, flags, mode);
        }
        if (g_deny_real && is_real_input_path(path)) {
            errno = EACCES;
            return -1;
        }
    }
    if (flags & O_CREAT) return real_openat64(dirfd, path, flags, mode);
    return real_openat64(dirfd, path, flags);
}

int __open_2(const char *path, int flags) {
    ensure_init();
    if (g_mode == 1) {
        int is_uinput, is_joy;
        uint32_t devid;
        if (strcmp(path, "/dev/uhid") == 0) return virtual_open(path, flags, 0);
        if (classify(path, &is_uinput, &is_joy, &devid) || classify_hidraw(path, NULL)) {
            return virtual_open(path, flags, 0);
        }
        if (g_deny_real && is_real_input_path(path)) {
            errno = EACCES;
            return -1;
        }
    }
    return real_open_2(path, flags);
}

int __open64_2(const char *path, int flags) {
    ensure_init();
    if (g_mode == 1) {
        int is_uinput, is_joy;
        uint32_t devid;
        if (strcmp(path, "/dev/uhid") == 0) return virtual_open(path, flags, 0);
        if (classify(path, &is_uinput, &is_joy, &devid) || classify_hidraw(path, NULL)) {
            return virtual_open(path, flags, 0);
        }
        if (g_deny_real && is_real_input_path(path)) {
            errno = EACCES;
            return -1;
        }
    }
    return real_open64_2(path, flags);
}

int __openat_2(int dirfd, const char *path, int flags) {
    ensure_init();
    if (g_mode == 1 && path && path[0] == '/') {
        int is_uinput, is_joy;
        uint32_t devid;
        if (strcmp(path, "/dev/uhid") == 0) return virtual_open(path, flags, 0);
        if (classify(path, &is_uinput, &is_joy, &devid) || classify_hidraw(path, NULL)) {
            return virtual_open(path, flags, 0);
        }
    }
    return real_openat_2(dirfd, path, flags);
}

int __openat64_2(int dirfd, const char *path, int flags) {
    ensure_init();
    if (g_mode == 1 && path && path[0] == '/') {
        int is_uinput, is_joy;
        uint32_t devid;
        if (strcmp(path, "/dev/uhid") == 0) return virtual_open(path, flags, 0);
        if (classify(path, &is_uinput, &is_joy, &devid) || classify_hidraw(path, NULL)) {
            return virtual_open(path, flags, 0);
        }
    }
    return real_openat64_2(dirfd, path, flags);
}

ssize_t read(int fd, void *buf, size_t count) {
    ensure_init();
    struct vfd *v = table_get(fd);
    if (g_mode == 1 && v && v->kind == KIND_UHID) {
        int real_fd = real_fd_of(fd);
        ssize_t r = real_read(real_fd, buf, count);
        if (getenv("VINPUT_DEBUG")) fprintf(stderr, "[vdbg] uhid read fd=%d n=%zd errno=%d\n", real_fd, r, r<0?errno:0);
        return r;
    }
    {
        struct vfd *hv = table_get(fd);
        if (g_mode == 1 && hv && hv->kind == KIND_HIDRAW) return hidraw_read(fd, hv, buf, count);
    }
    if (g_mode == 1 && is_virtual_fd(fd)) return read_virtual(fd, buf, count);
    return real_read(fd, buf, count);
}

ssize_t readv(int fd, const struct iovec *iov, int iovcnt) {
    ensure_init();
    if (g_mode == 1 && is_virtual_fd(fd)) {
        struct vfd *v = table_get(fd);
        if (!v) return -1;
        size_t rec = (v->kind == KIND_JOYDEV) ? sizeof(struct js_event)
                                              : sizeof(struct input_event);
        size_t total = 0;
        for (int i = 0; i < iovcnt; i++) total += iov[i].iov_len;
        if (total == 0) return 0;
        if (total < rec) {
            errno = EINVAL;
            return -1;
        }
        size_t done = 0;
        int real_fd = real_fd_of(fd);
        int n = read_one(real_fd, v, (char *)iov[0].iov_base, v->nonblock);
        if (n < 0) return -1;
        done += (size_t)n;
        int idx = 0;
        size_t off = (size_t)n;
        while (done + rec <= total) {
            while (idx < iovcnt && off >= iov[idx].iov_len) {
                off -= iov[idx].iov_len;
                idx++;
            }
            if (idx >= iovcnt) break;
            size_t space = iov[idx].iov_len - off;
            if (space < rec) break;
            n = read_one(real_fd, v, (char *)iov[idx].iov_base + off, 1);
            if (n < 0) {
                if (errno == EAGAIN || errno == EWOULDBLOCK) break;
                return -1;
            }
            done += (size_t)n;
            off += (size_t)n;
        }
        return (ssize_t)done;
    }
    return real_readv(fd, iov, iovcnt);
}

ssize_t __read_chk(int fd, void *buf, size_t count, size_t buflen) {
    ensure_init();
    if (g_mode == 1 && is_virtual_fd(fd)) {
        if (count > buflen) {
            extern void __chk_fail(void) __attribute__((noreturn));
            __chk_fail();
        }
        struct vfd *hv = table_get(fd);
        if (hv && hv->kind == KIND_HIDRAW) return hidraw_read(fd, hv, buf, count);
        return read_virtual(fd, buf, count);
    }
    return real_read_chk(fd, buf, count, buflen);
}

ssize_t write(int fd, const void *buf, size_t count) {
    ensure_init();
    if (g_mode == 1 && is_virtual_fd(fd)) {
        struct vfd *v = table_get(fd);
        if (getenv("VINPUT_DEBUG")) fprintf(stderr, "[vdbg] write fd=%d kind=%d count=%zu\n", fd, v?v->kind:-1, count);
        if (v && v->kind == KIND_UHID) {
            if (count < 4) { errno = EINVAL; return -1; }
            uint32_t ty;
            memcpy(&ty, buf, 4);
            char hex[16384];
            size_t hn = 0;
            const unsigned char *p = (const unsigned char *)buf + 4;
            for (size_t i = 0; i + 4 < count && hn + 2 < sizeof(hex); i++)
                hn += (size_t)snprintf(hex + hn, sizeof(hex) - hn, "%02x", p[i]);
            char req[16400];
            int rsn = snprintf(req, sizeof(req),
                     "{\"v\":1,\"id\":0,\"op\":\"uhid_write\",\"session_id\":%u,\"type\":%u,\"payload\":\"%s\"}",
                     v->handle_id, ty, hex);
            if (rsn < 0 || (size_t)rsn >= sizeof(req)) { errno = EMSGSIZE; return -1; }
            json_value *reply = NULL;
            pthread_mutex_lock(&v->rpc_lock);
            uint32_t id = ++v->next_id;
            int rc = vi_proto_rpc(v->control_fd, &id, req, &reply, NULL);
            pthread_mutex_unlock(&v->rpc_lock);
            if (reply) json_free(reply);
            if (getenv("VINPUT_DEBUG")) fprintf(stderr, "[vdbg] uhid write rpc rc=%d\n", rc);
            if (rc != 0) { errno = -rc; return -1; }
            return (ssize_t)count;
        }
        if (v && v->kind == KIND_HIDRAW) return hidraw_write(v, buf, count);
        if (v && v->kind == KIND_UINPUT) return write_uinput(v, buf, count);
        if (v && v->kind == KIND_EVDEV && v->ff_effects_max) {
            size_t rec = sizeof(struct input_event);
            if (count % rec != 0) { errno = EINVAL; return -1; }
            const struct input_event *ev = (const struct input_event *)buf;
            for (size_t i = 0; i < count / rec; i++) {
                if (ev[i].type != EV_FF) continue;
                char reqj[256];
                if (ev[i].code == FF_GAIN) {
                    /* Kernel EV_FF FF_GAIN: device-wide gain 0..65535. */
                    int g = ev[i].value < 0 ? 0 : (ev[i].value > 65535 ? 65535 : ev[i].value);
                    snprintf(reqj, sizeof(reqj),
                             "{\"v\":1,\"id\":0,\"op\":\"ff_gain\",\"handle_id\":%u,"
                             "\"gain\":%d}",
                             (unsigned)v->handle_id, g);
                } else {
                    /* EV_FF value is the repeat count (<=0 stops), not a bool. */
                    snprintf(reqj, sizeof(reqj),
                             "{\"v\":1,\"id\":0,\"op\":\"ff_play\",\"handle_id\":%u,"
                             "\"effect_id\":%u,\"count\":%d}",
                             (unsigned)v->handle_id, (unsigned)ev[i].code,
                             ev[i].value > 0 ? ev[i].value : 0);
                }
                json_value *reply = NULL;
                pthread_mutex_lock(&v->rpc_lock);
                uint32_t id = ++v->next_id;
                int rc = vi_proto_rpc(v->control_fd, &id, reqj, &reply, NULL);
                pthread_mutex_unlock(&v->rpc_lock);
                if (reply) json_free(reply);
                if (rc != 0) { errno = -rc; return -1; }
            }
            return (ssize_t)count;
        }
        errno = EOPNOTSUPP;
        return -1;
    }
    return real_write(fd, buf, count);
}

ssize_t writev(int fd, const struct iovec *iov, int iovcnt) {
    ensure_init();
    if (g_mode == 1 && is_virtual_fd(fd)) {
        struct vfd *v = table_get(fd);
        if (!v || v->kind != KIND_UINPUT) {
            errno = EOPNOTSUPP;
            return -1;
        }
        size_t total = 0;
        for (int i = 0; i < iovcnt; i++) total += iov[i].iov_len;
        char *tmp = (char *)malloc(total ? total : 1);
        if (!tmp) {
            errno = ENOMEM;
            return -1;
        }
        size_t off = 0;
        for (int i = 0; i < iovcnt; i++) {
            memcpy(tmp + off, iov[i].iov_base, iov[i].iov_len);
            off += iov[i].iov_len;
        }
        ssize_t n = write_uinput(v, tmp, total);
        free(tmp);
        return n;
    }
    return real_writev(fd, iov, iovcnt);
}

/* Tail-dispatch trampoline: forwards the original third argument register
 * without interpreting it, so unknown ioctl/fcntl requests on real FDs keep
 * their ABI. */
#if defined(__x86_64__)
#pragma GCC diagnostic push
#pragma GCC diagnostic ignored "-Wunused-parameter"
__attribute__((naked)) int vi_real_ioctl_tramp(void *p_real, int p_fd, unsigned long p_req, ...) {
    __asm__ volatile(
        "mov %rdi, %rax\n"
        "mov %rsi, %rdi\n"
        "mov %rdx, %rsi\n"
        "mov %rcx, %rdx\n"
        "jmp *%rax\n");
}
#pragma GCC diagnostic pop
#elif defined(__i386__)
/* On i386 every variadic argument is a 32-bit stack slot, so reading the
 * third argument as a pointer is ABI-equivalent for integer and pointer
 * requests. */
int vi_real_ioctl_tramp(void *real, int fd, unsigned long req, ...) {
    va_list ap;
    va_start(ap, req);
    void *arg = va_arg(ap, void *);
    va_end(ap);
    return ((int (*)(int, unsigned long, void *))real)(fd, req, arg);
}
#else
int vi_real_ioctl_tramp(void *real, int fd, unsigned long req, ...) {
    va_list ap;
    va_start(ap, req);
    void *arg = va_arg(ap, void *);
    va_end(ap);
    return ((int (*)(int, unsigned long, void *))real)(fd, req, arg);
}
#endif

int ioctl(int fd, unsigned long req, ...) {
    ensure_init();
    va_list ap;
    va_start(ap, req);
    void *arg = va_arg(ap, void *);
    va_end(ap);
    if (g_mode == 1 && is_virtual_fd(fd)) {
        struct vfd *v = table_get(fd);
        if (!v) return -1;
        if (v->kind == KIND_HIDRAW) return hidraw_ioctl(v, req, arg);
        if (v->kind == KIND_EVDEV) return evdev_ioctl(v, req, arg);
        if (v->kind == KIND_JOYDEV) return joydev_ioctl(v, req, arg);
        if (v->kind == KIND_UINPUT) return uinput_ioctl(v, req, arg);
    }
    return vi_real_ioctl_tramp((void *)real_ioctl, fd, req, arg);
}

int fcntl(int fd, int cmd, ...) {
    ensure_init();
    va_list ap;
    va_start(ap, cmd);
    void *arg = va_arg(ap, void *);
    va_end(ap);
    struct vfd *v = (g_mode == 1) ? table_get(fd) : NULL;
    if (v) {
        int real_fd = real_fd_of(fd);
        switch (cmd) {
        case F_GETFL:
            return (v->nonblock ? O_NONBLOCK : 0) | O_RDWR;
        case F_SETFL: {
            int flags = (int)(intptr_t)arg;
            v->nonblock = (flags & O_NONBLOCK) != 0;
            int nf = vi_real_ioctl_tramp((void *)real_fcntl, real_fd, F_GETFL, arg);
            if (nf >= 0)
                vi_real_ioctl_tramp((void *)real_fcntl, real_fd, F_SETFL,
                                    (void *)(long)((nf & ~O_NONBLOCK) | (v->nonblock ? O_NONBLOCK : 0)));
            return 0;
        }
        case F_GETFD:
            return g_cloexec[fd] ? FD_CLOEXEC : 0;
        case F_SETFD:
            g_cloexec[fd] = ((int)(intptr_t)arg & FD_CLOEXEC) != 0;
            vi_real_ioctl_tramp((void *)real_fcntl, real_fd, F_SETFD, arg);
            return 0;
        case F_DUPFD:
        case F_DUPFD_CLOEXEC: {
            int nfd = vi_real_ioctl_tramp((void *)real_fcntl, real_fd, cmd, arg);
            if (nfd < 0) return -1;
            v->refcount++;
            table_put(nfd, v, nfd);
            g_cloexec[nfd] = (cmd == F_DUPFD_CLOEXEC) ? 1 : 0;
            return nfd;
        }
        default:
            break;
        }
    }
    return vi_real_ioctl_tramp((void *)real_fcntl, fd, cmd, arg);
}

int close(int fd) {
    ensure_init();
    if (g_mode == 1) {
        pthread_mutex_lock(&g_inotify_lock);
        struct vi_inotify *in = inotify_find(fd);
        pthread_mutex_unlock(&g_inotify_lock);
        if (in) {
            inotify_destroy(in);
            return 0;
        }
        struct vfd *v = table_get(fd);
        if (v) {
            int real_fd = table_remove(fd);
            if (real_fd >= 0) real_close(real_fd);
            vfd_release(v);
            return 0;
        }
    }
    return real_close(fd);
}

int dup(int fd) {
    ensure_init();
    struct vfd *v = (g_mode == 1) ? table_get(fd) : NULL;
    if (v) {
        int nfd = real_dup(fd);
        if (nfd < 0) return -1;
        v->refcount++;
        table_put(nfd, v, nfd);
        g_cloexec[nfd] = 0;
        return nfd;
    }
    return real_dup(fd);
}

int dup2(int oldfd, int newfd) {
    ensure_init();
    if (oldfd == newfd) return newfd;
    struct vfd *v = (g_mode == 1) ? table_get(oldfd) : NULL;
    if (v) {
        int r = real_dup2(oldfd, newfd);
        if (r < 0) return -1; /* leave the previous newfd session intact */
        struct vfd *old = (g_mode == 1) ? table_get(newfd) : NULL;
        if (old && old != v) {
            table_remove(newfd);
            vfd_release(old);
        }
        if (!old || old != v) v->refcount++;
        table_put(newfd, v, newfd);
        g_cloexec[newfd] = 0;
        return newfd;
    }
    struct vfd *old = (g_mode == 1) ? table_get(newfd) : NULL;
    int r = real_dup2(oldfd, newfd);
    if (r < 0) return -1;
    if (old) {
        table_remove(newfd);
        vfd_release(old);
    }
    return r;
}

int dup3(int oldfd, int newfd, int flags) {
    ensure_init();
    if (oldfd == newfd) { errno = EINVAL; return -1; }
    struct vfd *v = (g_mode == 1) ? table_get(oldfd) : NULL;
    if (v) {
        int r = real_dup3(oldfd, newfd, flags);
        if (r < 0) return -1; /* leave the previous newfd session intact */
        struct vfd *old = (g_mode == 1) ? table_get(newfd) : NULL;
        if (old && old != v) {
            table_remove(newfd);
            vfd_release(old);
        }
        if (!old || old != v) v->refcount++;
        table_put(newfd, v, newfd);
        g_cloexec[newfd] = (flags & O_CLOEXEC) ? 1 : 0;
        return newfd;
    }
    return real_dup3(oldfd, newfd, flags);
}

/* ---- stat / access ---- */

static void fill_stat(struct vfd *v, struct stat *st) {
    memset(st, 0, sizeof(*st));
    if (v->kind == KIND_HIDRAW) {
        st->st_mode = S_IFCHR | 0660;
        st->st_nlink = 1;
        st->st_uid = getuid();
        st->st_gid = getgid();
        st->st_rdev = makedev(511, v->hidraw_minor);
        st->st_blksize = 4096;
        return;
    }
    st->st_mode = S_IFCHR | 0600;
    st->st_nlink = 1;
    st->st_uid = getuid();
    st->st_gid = getgid();
    uint64_t minor;
    if (v->device_id >= PERSIST_DEV_BASE)
        minor = PERSIST_MINOR_BASE + 2 * (v->device_id - PERSIST_DEV_BASE);
    else if (v->kind == KIND_JOYDEV)
        minor = 1001 + 2 * (v->device_id - 1);
    else
        minor = 1000 + 2 * (v->device_id - 1);
    st->st_rdev = makedev(13, minor);
    st->st_blksize = 4096;
}

/* Lexically normalize an absolute path: collapse duplicate '/', drop trailing
 * '/' (except root), resolve "." and ".." (safe: /dev/input has no symlinks).
 * Only used to recognise virtual paths; the original path is passed to the real
 * implementation for non-virtual access. */
static char *vnorm(const char *path) {
    size_t len = strlen(path);
    char *out = (char *)malloc(len + 2);
    if (!out) return NULL;
    size_t o = 0;
    const char *p = path;
    out[o++] = '/';
    while (*p) {
        while (*p == '/') p++;
        if (!*p) break;
        const char *start = p;
        while (*p && *p != '/') p++;
        size_t clen = (size_t)(p - start);
        if (clen == 1 && start[0] == '.') continue;
        if (clen == 2 && start[0] == '.' && start[1] == '.') {
            if (o > 1) {
                o--;
                while (o > 1 && out[o - 1] != '/') o--;
                if (o > 1) o--;
            }
            continue;
        }
        if (o > 1) out[o++] = '/';
        memcpy(out + o, start, clen);
        o += clen;
    }
    out[o] = '\0';
    return out;
}

/* Fetch the daemon's op:list reply (caller json_free's it). */
static json_value *vi_list_reply(void) {
    const char *sock = g_socket[0] ? g_socket : NULL;
    if (!sock) return NULL;
    int fd = -1;
    if (vi_proto_connect(sock, 1000, "admin", &fd) != 0) return NULL;
    json_value *reply = NULL;
    uint32_t id = 1;
    if (vi_proto_rpc(fd, &id, "{\"v\":1,\"id\":0,\"op\":\"list\"}", &reply, NULL) != 0) {
        close(fd);
        return NULL;
    }
    close(fd);
    return reply;
}

/* Find a device descriptor whose event_node / js_node basename == name. */
static const json_value *desc_find(const json_value *reply, const char *name, int *is_js) {
    const json_value *devices = json_obj_get(json_obj_get(reply, "result"), "devices");
    if (!devices || devices->t != J_ARR) return NULL;
    for (size_t i = 0; i < devices->n_items; i++) {
        const json_value *d = devices->items[i];
        const json_value *x = json_obj_get(d, "event_node");
        if (x && x->t == J_STR) {
            const char *b = strrchr(x->s, '/');
            b = b ? b + 1 : x->s;
            if (strcmp(b, name) == 0) { if (is_js) *is_js = 0; return d; }
        }
        x = json_obj_get(d, "js_node");
        if (x && x->t == J_STR) {
            const char *b = strrchr(x->s, '/');
            b = b ? b + 1 : x->s;
            if (strcmp(b, name) == 0) { if (is_js) *is_js = 1; return d; }
        }
    }
    return NULL;
}

static void fill_stat_desc(const json_value *d, int is_js, struct stat *st) {
    memset(st, 0, sizeof(*st));
    st->st_mode = S_IFCHR | 0600;
    st->st_nlink = 1;
    st->st_uid = getuid();
    st->st_gid = getgid();
    int ok = 0;
    const json_value *xd = json_obj_get(d, is_js ? "js_devnum" : "event_devnum");
    unsigned maj = (unsigned)json_as_num(json_obj_get(xd, "major"), &ok);
    unsigned min = (unsigned)json_as_num(json_obj_get(xd, "minor"), &ok);
    st->st_rdev = makedev(maj, min);
    st->st_blksize = 4096;
}

/* Virtual /dev/input directory mtime: the broker revision (changes on
 * add/remove, stable otherwise). 0 when the broker is absent. */
static time_t vi_dir_mtime(void) {
    json_value *reply = vi_list_reply();
    if (!reply) return 0;
    const json_value *rev = json_obj_get(json_obj_get(reply, "result"), "revision");
    time_t t = 0;
    if (rev && rev->t == J_STR)
        t = (time_t)strtoll(rev->s, NULL, 10);
    else if (rev) {
        int ok = 0;
        long long v = json_as_num(rev, &ok);
        if (ok) t = (time_t)v;
    }
    json_free(reply);
    return t;
}

static void fill_dir_stat(struct stat *st, time_t mtime);

/* Resolve a virtual input path.
 *  1 = filled (virtual dir or device), 0 = not a virtual path (delegate),
 * -1 = virtual path that does not exist (ENOENT),
 * -2 = non-directory with a trailing slash (ENOTDIR). */
static int virtual_stat(const char *path, struct stat *st) {
    if (path[0] != '/') return 0;
    size_t plen = strlen(path);
    int trailing = plen > 1 && path[plen - 1] == '/';
    char *n = vnorm(path);
    if (!n) return 0;
    int r = 0;
    if (strcmp(n, "/dev/input") == 0) {
        fill_dir_stat(st, vi_dir_mtime());
        r = 1;
    } else if (strcmp(n, "/dev/uinput") == 0 || strcmp(n, "/dev/input/uinput") == 0) {
        struct vfd tmp;
        memset(&tmp, 0, sizeof(tmp));
        tmp.kind = KIND_UINPUT;
        fill_stat(&tmp, st);
        r = trailing ? -2 : 1; /* uinput is a char node, not a directory */
    } else if (strcmp(n, "/dev/uhid") == 0) {
        /* Advertise the virtual UHID node only to producers in virtual mode;
         * consumers and VINPUT_MODE=off keep the existing (absent) behaviour. */
        if (g_mode == 1 && (g_role & 1)) {
            struct vfd tmp;
            memset(&tmp, 0, sizeof(tmp));
            tmp.kind = KIND_UHID;
            fill_stat(&tmp, st);
            r = trailing ? -2 : 1; /* char node, not a directory */
        } else {
            r = 0; /* not advertised: delegate to the real FS */
        }
    } else if (strncmp(n, "/dev/hidraw", 11) == 0) {
        uint32_t hminor = 0;
        if (classify_hidraw(n, &hminor)) {
            json_value *reply = vi_list_reply();
            if (!reply) {
                r = 0;
            } else {
                const json_value *devices = json_obj_get(json_obj_get(reply, "result"), "devices");
                int found = 0;
                if (devices && devices->t == J_ARR) {
                    for (size_t i = 0; i < devices->n_items && !found; i++) {
                        const json_value *d = devices->items[i];
                        const json_value *x = json_obj_get(d, "hidraw_node");
                        if (x && x->t == J_STR) {
                            const char *b = strrchr(x->s, '/');
                            b = b ? b + 1 : x->s;
                            if (strcmp(b, n + 5) == 0) {
                                memset(st, 0, sizeof(*st));
                                st->st_mode = S_IFCHR | 0660;
                                st->st_nlink = 1;
                                st->st_uid = getuid();
                                st->st_gid = getgid();
                                int okd = 0;
                                const json_value *xd = json_obj_get(d, "hidraw_devnum");
                                unsigned maj = (unsigned)json_as_num(json_obj_get(xd, "major"), &okd);
                                unsigned min = (unsigned)json_as_num(json_obj_get(xd, "minor"), &okd);
                                st->st_rdev = makedev(maj, min);
                                st->st_blksize = 4096;
                                found = 1;
                            }
                        }
                    }
                }
                json_free(reply);
                r = found ? (trailing ? -2 : 1) : -1;
            }
        }
    } else if (strncmp(n, "/dev/input/", 11) == 0) {
        const char *name = n + 11;
        if (name[0] && strchr(name, '/') == NULL) {
            int is_uinput, is_joy;
            uint32_t devid;
            if (classify(n, &is_uinput, &is_joy, &devid)) {
                if (devid >= PERSIST_DEV_BASE) {
                    /* Persistent nodes exist only while the broker is up. */
                    json_value *reply = vi_list_reply();
                    if (!reply) {
                        r = 0; /* broker absent: leave to the real FS */
                    } else {
                        json_free(reply);
                        struct vfd tmp;
                        memset(&tmp, 0, sizeof(tmp));
                        tmp.kind = is_joy ? KIND_JOYDEV : KIND_EVDEV;
                        tmp.device_id = devid;
                        fill_stat(&tmp, st);
                        r = trailing ? -2 : 1;
                    }
                } else {
                    json_value *reply = vi_list_reply();
                    if (!reply) {
                        r = 0; /* broker absent: leave to the real FS */
                    } else {
                        int is_js = 0;
                        const json_value *d = desc_find(reply, name, &is_js);
                        if (d) {
                            fill_stat_desc(d, is_js, st);
                            r = trailing ? -2 : 1; /* eventN is a char node */
                        } else {
                            r = -1;
                        }
                        json_free(reply);
                    }
                }
            } else {
                r = 0; /* not a virtual name pattern */
            }
        } else {
            r = 0; /* nested path (nonexistent intermediate): delegate */
        }
    }
    free(n);
    return r;
}

/* access(2) semantics for a virtual object (owned by the current user). */
static int virtual_access(const struct stat *st, int mode) {
    if (mode == F_OK) return 0;
    mode_t m = st->st_mode;
    if ((mode & R_OK) && !(m & S_IRUSR)) { errno = EACCES; return -1; }
    if ((mode & W_OK) && !(m & S_IWUSR)) { errno = EACCES; return -1; }
    if ((mode & X_OK) && !(m & S_IXUSR)) { errno = EACCES; return -1; }
    return 0;
}

static void fill_statx(struct statx *stx, const struct stat *st, unsigned int mask) {
    memset(stx, 0, sizeof(*stx));
    /* Only the basic-stats fields are provided; report exactly those (a subset
     * of what the caller requested). */
    stx->stx_mask = mask & STATX_BASIC_STATS;
    stx->stx_blksize = st->st_blksize;
    stx->stx_nlink = st->st_nlink;
    stx->stx_uid = st->st_uid;
    stx->stx_gid = st->st_gid;
    stx->stx_mode = st->st_mode;
    stx->stx_ino = st->st_ino;
    stx->stx_size = st->st_size;
    stx->stx_blocks = st->st_blocks;
    stx->stx_dev_major = major(st->st_dev);
    stx->stx_dev_minor = minor(st->st_dev);
    stx->stx_rdev_major = major(st->st_rdev);
    stx->stx_rdev_minor = minor(st->st_rdev);
    stx->stx_mtime.tv_sec = st->st_mtime;
    stx->stx_ctime.tv_sec = st->st_ctime;
    stx->stx_atime.tv_sec = st->st_atime;
}

static void fill_dir_stat(struct stat *st, time_t mtime) {
    memset(st, 0, sizeof(*st));
    st->st_mode = S_IFDIR | 0755;
    st->st_nlink = 2;
    st->st_uid = getuid();
    st->st_gid = getgid();
    st->st_mtime = mtime;
    st->st_ctime = mtime;
    st->st_atime = mtime;
    st->st_blksize = 4096;
}

int stat(const char *path, struct stat *st) {
    ensure_init();
    if (g_mode == 1) {
        int r = virtual_stat(path, st);
        if (r == 1) return 0;
        if (r == -2) { errno = ENOTDIR; return -1; }
        if (r == -1) { errno = ENOENT; return -1; }
    }
    if (uhid_real_denied(path)) { errno = EACCES; return -1; }
    return real_stat(path, st);
}

int lstat(const char *path, struct stat *st) {
    ensure_init();
    if (g_mode == 1) {
        int r = virtual_stat(path, st);
        if (r == 1) return 0;
        if (r == -2) { errno = ENOTDIR; return -1; }
        if (r == -1) { errno = ENOENT; return -1; }
    }
    if (uhid_real_denied(path)) { errno = EACCES; return -1; }
    return real_lstat ? real_lstat(path, st) : -1;
}

int fstat(int fd, struct stat *st) {
    ensure_init();
    struct vfd *v = table_get(fd);
    if (v) {
        fill_stat(v, st);
        return 0;
    }
    return real_fstat(fd, st);
}

int fstatat(int dirfd, const char *path, struct stat *st, int flags) {
    ensure_init();
    if (g_mode == 1 && path[0] == '/') {
        int r = virtual_stat(path, st);
        if (r == 1) return 0;
        if (r == -2) { errno = ENOTDIR; return -1; }
        if (r == -1) { errno = ENOENT; return -1; }
    }
    /* Relative paths (dirfd-relative) are delegated: the virtual /dev/input is
     * reachable via absolute paths and opendir/readdir (no virtual dirfd). */
    if (uhid_real_denied(path)) { errno = EACCES; return -1; }
    return real_fstatat(dirfd, path, st, flags);
}

int statx(int dirfd, const char *path, int flags, unsigned int mask, struct statx *stx) {
    ensure_init();
    if (g_mode == 1 && path && path[0] == '/') {
        struct stat st;
        int r = virtual_stat(path, &st);
        if (r == 1) { fill_statx(stx, &st, mask); return 0; }
        if (r == -2) { errno = ENOTDIR; return -1; }
        if (r == -1) { errno = ENOENT; return -1; }
    }
    if (uhid_real_denied(path)) { errno = EACCES; return -1; }
    return real_statx ? real_statx(dirfd, path, flags, mask, stx) : -1;
}

int access(const char *path, int mode) {
    ensure_init();
    if (g_mode == 1) {
        struct stat st;
        int r = virtual_stat(path, &st);
        if (r == 1) return virtual_access(&st, mode);
        if (r == -2) { errno = ENOTDIR; return -1; }
        if (r == -1) { errno = ENOENT; return -1; }
    }
    if (uhid_real_denied(path)) { errno = EACCES; return -1; }
    return real_access(path, mode);
}

int faccessat(int dirfd, const char *path, int mode, int flags) {
    ensure_init();
    if (g_mode == 1 && path[0] == '/') {
        struct stat st;
        int r = virtual_stat(path, &st);
        if (r == 1) return virtual_access(&st, mode);
        if (r == -2) { errno = ENOTDIR; return -1; }
        if (r == -1) { errno = ENOENT; return -1; }
    }
    if (uhid_real_denied(path)) { errno = EACCES; return -1; }
    return real_faccessat(dirfd, path, mode, flags);
}

/* ---- uinput builder ---- */

static int uinput_ioctl(struct vfd *v, unsigned long req, void *arg) {
    switch (req) {
    case UI_GET_VERSION:
        *(int *)arg = 5;
        return 0;
    case UI_SET_EVBIT: {
        int code = (int)(intptr_t)arg;
        if (code < 0 || code > 0x1f) { errno = EINVAL; return -1; }
        v->ev_bits[code / 16] |= (uint16_t)(1u << (code % 16));
        return 0;
    }
    case UI_SET_KEYBIT: {
        int code = (int)(intptr_t)arg;
        if (code < 0 || code >= MAX_KEYS) { errno = EINVAL; return -1; }
        for (int i = 0; i < v->nkeys; i++)
            if (v->keys[i] == code) return 0;
        if (v->nkeys >= MAX_KEYS) { errno = ENOSPC; return -1; }
        v->keys[v->nkeys++] = (uint16_t)code;
        return 0;
    }
    case UI_SET_ABSBIT: {
        int code = (int)(intptr_t)arg;
        if (code < 0 || code >= MAX_ABS) { errno = EINVAL; return -1; }
        return 0;
    }
    case UI_SET_PROPBIT: {
        int code = (int)(intptr_t)arg;
        if (code < 0 || code >= MAX_PROPS) { errno = EINVAL; return -1; }
        for (int i = 0; i < v->nprops; i++)
            if (v->props[i] == code) return 0;
        if (v->nprops >= MAX_PROPS) { errno = ENOSPC; return -1; }
        v->props[v->nprops++] = (uint16_t)code;
        return 0;
    }
    case UI_SET_RELBIT: {
        int code = (int)(intptr_t)arg;
        if (code < 0 || code >= MAX_REL) { errno = EINVAL; return -1; }
        for (int i = 0; i < v->nrel; i++)
            if (v->rel[i] == code) return 0;
        if (v->nrel >= MAX_REL) { errno = ENOSPC; return -1; }
        v->rel[v->nrel++] = (uint16_t)code;
        return 0;
    }
    case UI_SET_MSCBIT: {
        int code = (int)(intptr_t)arg;
        if (code < 0 || code >= MAX_MSC) { errno = EINVAL; return -1; }
        for (int i = 0; i < v->nmsc; i++)
            if (v->msc[i] == code) return 0;
        if (v->nmsc >= MAX_MSC) { errno = ENOSPC; return -1; }
        v->msc[v->nmsc++] = (uint16_t)code;
        return 0;
    }
    case UI_SET_FFBIT: {
        int code = (int)(intptr_t)arg;
        if (code != FF_RUMBLE && code != FF_PERIODIC && code != FF_CONSTANT &&
            code != FF_SINE && code != FF_RAMP && code != FF_GAIN) { errno = EINVAL; return -1; }
        for (int i = 0; i < v->nff; i++)
            if (v->ff[i] == code) return 0;
        if (v->nff >= MAX_FF) { errno = ENOSPC; return -1; }
        v->ff[v->nff++] = (uint16_t)code;
        return 0;
    }
    case UI_DEV_SETUP: {
        struct uinput_setup *s = (struct uinput_setup *)arg;
        snprintf(v->name, sizeof(v->name), "%s", s->name);
        v->bustype = s->id.bustype;
        v->vendor = s->id.vendor;
        v->product = s->id.product;
        v->version = s->id.version;
        v->ff_effects_max = s->ff_effects_max;
        return 0;
    }
    case UI_ABS_SETUP: {
        struct uinput_abs_setup *s = (struct uinput_abs_setup *)arg;
        int i;
        for (i = 0; i < v->nabs; i++)
            if (v->abs[i].code == s->code) break;
        if (i >= MAX_ABS) { errno = ENOSPC; return -1; }
        if (i == v->nabs) v->nabs++;
        v->abs[i].code = s->code;
        v->abs[i].min = s->absinfo.minimum;
        v->abs[i].max = s->absinfo.maximum;
        v->abs[i].fuzz = s->absinfo.fuzz;
        v->abs[i].flat = s->absinfo.flat;
        v->abs[i].resolution = s->absinfo.resolution;
        v->abs[i].initial = s->absinfo.value;
        v->abs_value[i] = s->absinfo.value;
        return 0;
    }
    case UI_SET_PHYS:
        snprintf(v->phys, sizeof(v->phys), "%s", (const char *)arg);
        return 0;
    case UI_DEV_CREATE: {
        if (v->created) return 0;
        /* Reset any stale persistent state from a previous create on this FD. */
        v->persistent = 0;
        v->persist_profile[0] = '\0';
        int kind = 1;
        const char *profile = g_persist_mode ? detect_persist_profile(v, &kind) : NULL;
        json_value *reply = NULL;
        uint32_t id = 1;
        int rc = 0;
        /* Gamepad slot0 specifically may fall back to a dynamic device when
         * the persistent slot has not been created (ENOENT): this keeps
         * today's behaviour for deployments that never create slot0.  All
         * other attach failures remain hard errors (no silent fallback). */
        for (int attempt = 0; attempt < 2; attempt++) {
            json_buf b;
            jb_init(&b);
            if (profile) {
                /* P5 stage 2: attach to the matching persistent logical device.
                 * The descriptor is built from the real uinput capabilities. */
                JB(&b, "{\"v\":1,\"id\":0,\"op\":\"persist_attach\",\"profile\":");
                jb_str(&b, profile);
                JB(&b, ",\"descriptor\":");
                build_desc_obj(&b, v, kind, 0);
                JB(&b, "}");
            } else {
                JB(&b, "{\"v\":1,\"id\":0,\"op\":\"create\",\"descriptor\":");
                build_desc_obj(&b, v, 1, 1);
                JB(&b, "}");
            }
            pthread_mutex_lock(&v->rpc_lock);
            rc = vi_proto_rpc_fd(v->control_fd, &id, b.data, &reply, NULL,
                                 v->token_fd);
            pthread_mutex_unlock(&v->rpc_lock);
            jb_free(&b);
            if (rc == 0) break;
            if (reply) { json_free(reply); reply = NULL; }
            if (profile && rc == -ENOENT && strcmp(profile, "vinput-gamepad0-v1") == 0) {
                profile = NULL;
                continue;
            }
            v->created = 0;
            v->device_id = 0;
            errno = -rc;
            return -1;
        }
        int ok = 0;
        long long devid = json_as_num(json_obj_get(json_obj_get(reply, "result"), "device_id"), &ok);
        json_free(reply);
        if (!ok) {
            errno = EPROTO;
            return -1;
        }
        v->device_id = (uint32_t)devid;
        v->created = 1;
        if (profile) {
            v->persistent = 1;
            snprintf(v->persist_profile, sizeof(v->persist_profile), "%s", profile);
        }
        return 0;
    }
    case UI_DEV_DESTROY: {
        if (!v->created) return 0;
        char req[128];
        if (v->persistent) {
            snprintf(req, sizeof(req),
                     "{\"v\":1,\"id\":0,\"op\":\"persist_detach\",\"profile\":\"%s\"}",
                     v->persist_profile);
        } else {
            snprintf(req, sizeof(req), "{\"v\":1,\"id\":0,\"op\":\"destroy\",\"device_id\":%u}",
                     (unsigned)v->device_id);
        }
        json_value *reply = NULL;
        uint32_t id = 1;
        pthread_mutex_lock(&v->rpc_lock);
        int rc = vi_proto_rpc(v->control_fd, &id, req, &reply, NULL);
        pthread_mutex_unlock(&v->rpc_lock);
        if (reply) json_free(reply);
        /* Reset builder + persistent state so a subsequent UI_DEV_CREATE on the
         * same FD starts clean (no leaked keys/rel/abs/ff or stale lease). */
        v->persistent = 0;
        v->persist_profile[0] = '\0';
        v->device_id = 0;
        v->nkeys = v->nrel = v->nabs = v->nprops = v->nmsc = v->nff = 0;
        v->njoyb = v->njoya = 0;
        memset(v->ev_bits, 0, sizeof(v->ev_bits));
        v->pending_count = 0;
        v->created = 0;
        if (rc != 0) {
            errno = -rc;
            return -1;
        }
        return 0;
    }
    case UI_BEGIN_FF_UPLOAD: {
        struct uinput_ff_upload *u = (struct uinput_ff_upload *)arg;
        char reqj[512];
        snprintf(reqj, sizeof(reqj),
                 "{\"v\":1,\"id\":0,\"op\":\"ff_begin_upload\",\"device_id\":%u,\"request_id\":%u}",
                 (unsigned)v->device_id, (unsigned)u->request_id);
        json_value *reply = NULL;
        pthread_mutex_lock(&v->rpc_lock);
        uint32_t id = ++v->next_id;
        int rc = vi_proto_rpc(v->control_fd, &id, reqj, &reply, NULL);
        pthread_mutex_unlock(&v->rpc_lock);
        if (rc != 0) { if (reply) json_free(reply); errno = -rc; return -1; }
        const json_value *e = json_obj_get(json_obj_get(reply, "result"), "effect");
        int ok = 0;
        int ok2 = 0;
        long long eid = json_as_num(json_obj_get(json_obj_get(reply, "result"), "effect_id"), &ok2);
        u->effect.type = FF_RUMBLE;
        u->effect.id = ok2 ? (int)eid : (int)u->request_id;
        const json_value *old = json_obj_get(json_obj_get(reply, "result"), "old");
        u->old.id = (short)json_as_num(json_obj_get(old, "id"), &ok);
        u->old.u.rumble.strong_magnitude = (short)json_as_num(json_obj_get(old, "strong"), &ok);
        u->old.u.rumble.weak_magnitude = (short)json_as_num(json_obj_get(old, "weak"), &ok);
        u->old.replay.length = (unsigned short)json_as_num(json_obj_get(old, "length_ms"), &ok);
        u->effect.u.rumble.strong_magnitude = (short)json_as_num(json_obj_get(e, "strong"), &ok);
        u->effect.u.rumble.weak_magnitude = (short)json_as_num(json_obj_get(e, "weak"), &ok);
        u->effect.replay.length = (unsigned short)json_as_num(json_obj_get(e, "length_ms"), &ok);
        u->effect.replay.delay = (unsigned short)json_as_num(json_obj_get(e, "delay_ms"), &ok);
        json_free(reply);
        return 0;
    }
    case UI_END_FF_UPLOAD: {
        struct uinput_ff_upload *u = (struct uinput_ff_upload *)arg;
        char reqj[256];
        snprintf(reqj, sizeof(reqj),
                 "{\"v\":1,\"id\":0,\"op\":\"ff_end_upload\",\"device_id\":%u,\"request_id\":%u,\"retval\":%d}",
                 (unsigned)v->device_id, (unsigned)u->request_id,
                 u->retval);
        json_value *reply = NULL;
        pthread_mutex_lock(&v->rpc_lock);
        uint32_t id = ++v->next_id;
        int rc = vi_proto_rpc(v->control_fd, &id, reqj, &reply, NULL);
        pthread_mutex_unlock(&v->rpc_lock);
        if (reply) json_free(reply);
        if (rc != 0) { errno = -rc; return -1; }
        return 0;
    }
    case UI_BEGIN_FF_ERASE: {
        struct uinput_ff_erase *e = (struct uinput_ff_erase *)arg;
        char reqj[256];
        snprintf(reqj, sizeof(reqj),
                 "{\"v\":1,\"id\":0,\"op\":\"ff_begin_erase\",\"device_id\":%u,\"request_id\":%u}",
                 (unsigned)v->device_id, (unsigned)e->request_id);
        json_value *reply = NULL;
        pthread_mutex_lock(&v->rpc_lock);
        uint32_t id = ++v->next_id;
        int rc = vi_proto_rpc(v->control_fd, &id, reqj, &reply, NULL);
        pthread_mutex_unlock(&v->rpc_lock);
        if (rc != 0) { if (reply) json_free(reply); errno = -rc; return -1; }
        int ok = 0;
        long long eid = json_as_num(json_obj_get(json_obj_get(reply, "result"), "effect_id"), &ok);
        json_free(reply);
        if (!ok) { errno = EPROTO; return -1; }
        e->effect_id = (__u32)eid;
        return 0;
    }
    case UI_END_FF_ERASE: {
        struct uinput_ff_erase *e = (struct uinput_ff_erase *)arg;
        char reqj[256];
        snprintf(reqj, sizeof(reqj),
                 "{\"v\":1,\"id\":0,\"op\":\"ff_end_erase\",\"device_id\":%u,\"effect_id\":%u,\"request_id\":%u,\"retval\":%d}",
                 (unsigned)v->device_id, (unsigned)e->effect_id, (unsigned)e->request_id, e->retval);
        json_value *reply = NULL;
        pthread_mutex_lock(&v->rpc_lock);
        uint32_t id = ++v->next_id;

        int rc = vi_proto_rpc(v->control_fd, &id, reqj, &reply, NULL);

        pthread_mutex_unlock(&v->rpc_lock);
        if (reply) json_free(reply);
        if (rc != 0) { errno = -rc; return -1; }
        return 0;
    }
    default:
        if (_IOC_TYPE(req) == 'U' && _IOC_NR(req) == _IOC_NR(UI_GET_SYSNAME(0))) {
            size_t len = _IOC_SIZE(req);
            if (len == 0) { errno = EINVAL; return -1; }
            char sysname[32];
            snprintf(sysname, sizeof(sysname), "input%u",
                     1000 + (v->device_id ? v->device_id - 1 : 0));
            size_t n = strlen(sysname);
            if (n >= len) n = len - 1;
            memcpy(arg, sysname, n);
            ((char *)arg)[n] = '\0';
            return (int)n + 1;
        }
        errno = ENOTTY;
        return -1;
    }
}