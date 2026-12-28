/* SPDX-License-Identifier: MPL-2.0 */
/* T22 RED: standard uinput FF producer with explicit BEGIN/END control. */
#define _GNU_SOURCE
#include <errno.h>
#include <fcntl.h>
#include <linux/input.h>
#include <linux/uinput.h>
#include <poll.h>
#include <stdarg.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/ioctl.h>
#include <unistd.h>

static const char *ctl_path;
static int fail_mode;
static int effects[16];

static void logmsg(const char *fmt, ...) {
    va_list ap;
    va_start(ap, fmt);
    vfprintf(stdout, fmt, ap);
    va_end(ap);
    fputc('\n', stdout);
    fflush(stdout);
}

static int wait_ctl(char *buf, size_t len) {
    if (!ctl_path) return -1;
    for (int i = 0; i < 300; i++) {
        FILE *f = fopen(ctl_path, "r");
        if (f) {
            if (fgets(buf, (int)len, f)) { fclose(f); buf[strcspn(buf, "\n")] = '\0'; return 0; }
            fclose(f);
        }
        usleep(10000);
    }
    return -1;
}

static int check_effect(const struct ff_effect *e) {
    if (e->type != FF_RUMBLE || e->id < 0 || e->id >= 16) return -1;
    if (e->u.rumble.strong_magnitude != 24576 || e->u.rumble.weak_magnitude != 4096) return -1;
    if (e->replay.length != 100) return -1;
    return 0;
}

int main(int argc, char **argv) {
    ctl_path = argc > 1 ? argv[1] : NULL;
    fail_mode = argc > 2 && strcmp(argv[2], "err") == 0;

    int fd = open("/dev/uinput", O_RDWR | O_NONBLOCK);
    if (fd < 0) { logmsg("open: %s", strerror(errno)); return 1; }
    if (ioctl(fd, UI_SET_EVBIT, EV_KEY) < 0) { logmsg("evbit key: %s", strerror(errno)); return 1; }
    if (ioctl(fd, UI_SET_EVBIT, EV_FF) < 0) { logmsg("evbit ff: %s", strerror(errno)); return 1; }
    if (ioctl(fd, UI_SET_FFBIT, FF_RUMBLE) < 0) { logmsg("ffbit: %s", strerror(errno)); return 1; }
    if (ioctl(fd, UI_SET_KEYBIT, BTN_SOUTH) < 0) { logmsg("keybit: %s", strerror(errno)); return 1; }
    struct uinput_setup setup;
    memset(&setup, 0, sizeof(setup));
    setup.id.bustype = BUS_USB;
    setup.id.vendor = 0x045e;
    setup.id.product = 0x028e;
    setup.id.version = 0x0114;
    setup.ff_effects_max = 16;
    snprintf(setup.name, sizeof(setup.name), "Virtual uinput FF pad");
    if (ioctl(fd, UI_DEV_SETUP, &setup) < 0) { logmsg("setup: %s", strerror(errno)); return 1; }
    if (ioctl(fd, UI_DEV_CREATE) < 0) { logmsg("create: %s", strerror(errno)); return 1; }
    logmsg("READY");

    for (;;) {
        struct pollfd p = { .fd = fd, .events = POLLIN };
        int rc = poll(&p, 1, 5000);
        if (rc == 0) { logmsg("TIMEOUT"); return 1; }
        if (rc < 0) { if (errno == EINTR) continue; logmsg("poll: %s", strerror(errno)); return 1; }
        struct input_event ev;
        ssize_t n = read(fd, &ev, sizeof(ev));
        if (n != (ssize_t)sizeof(ev)) { logmsg("read: %zd", n); return 1; }
        if (ev.type == EV_UINPUT && ev.code == UI_FF_UPLOAD) {
            struct uinput_ff_upload up;
            memset(&up, 0, sizeof(up));
            up.request_id = (uint32_t)ev.value;
            if (ioctl(fd, UI_BEGIN_FF_UPLOAD, &up) < 0) { logmsg("begin_upload: %s", strerror(errno)); return 1; }
            logmsg("BEGIN %u id=%d old=%d", up.request_id, up.effect.id, effects[up.effect.id]);
            if (check_effect(&up.effect) != 0) { logmsg("BAD_EFFECT"); return 1; }
            effects[up.effect.id] = 1;
            char cmd[64];
            if (wait_ctl(cmd, sizeof(cmd)) != 0) { logmsg("CTL_EOF"); return 1; }
            up.retval = fail_mode ? -EINVAL : 0;
            if (ioctl(fd, UI_END_FF_UPLOAD, &up) < 0) { logmsg("end_upload: %s", strerror(errno)); return 1; }
            logmsg("END %u retval=%d", up.request_id, up.retval);
            if (fail_mode) return 0;
        } else if (ev.type == EV_UINPUT && ev.code == UI_FF_ERASE) {
            struct uinput_ff_erase er;
            memset(&er, 0, sizeof(er));
            er.request_id = (uint32_t)ev.value;
            if (ioctl(fd, UI_BEGIN_FF_ERASE, &er) < 0) { logmsg("begin_erase: %s", strerror(errno)); return 1; }
            logmsg("BEGIN_ERASE %u effect=%u", er.request_id, er.effect_id);
            char cmd[64];
            if (wait_ctl(cmd, sizeof(cmd)) != 0) { logmsg("CTL_EOF"); return 1; }
            er.retval = 0;
            if (ioctl(fd, UI_END_FF_ERASE, &er) < 0) { logmsg("end_erase: %s", strerror(errno)); return 1; }
            logmsg("END_ERASE %u retval=0", er.request_id);
            logmsg("DONE");
            return 0;
        } else if (ev.type == EV_FF) {
            logmsg("EVFF id=%u value=%d", ev.code, ev.value);
        }
    }
}