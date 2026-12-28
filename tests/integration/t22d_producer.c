/* SPDX-License-Identifier: MPL-2.0 */
/* T22d RED: effect update (old) and EV_FF play/stop ids. */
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
static int uploads;
static void logmsg(const char *f, ...) { va_list a; va_start(a, f); vfprintf(stdout, f, a); va_end(a); fputc('\n', stdout); fflush(stdout); }
static int wait_ctl(char *b, size_t n) {
    if (!ctl_path) return -1;
    for (int i = 0; i < 300; i++) { FILE *f = fopen(ctl_path, "r"); if (f) { if (fgets(b, (int)n, f)) { fclose(f); b[strcspn(b, "\n")] = 0; return 0; } fclose(f); } usleep(10000); }
    return -1;
}
int main(int argc, char **argv) {
    ctl_path = argc > 1 ? argv[1] : NULL;
    int fd = open("/dev/uinput", O_RDWR | O_NONBLOCK);
    if (fd < 0) return 1;
    ioctl(fd, UI_SET_EVBIT, EV_KEY); ioctl(fd, UI_SET_EVBIT, EV_FF); ioctl(fd, UI_SET_FFBIT, FF_RUMBLE); ioctl(fd, UI_SET_KEYBIT, BTN_SOUTH);
    struct uinput_setup s; memset(&s, 0, sizeof(s));
    s.id.bustype = BUS_USB; s.id.vendor = 0x045e; s.id.product = 0x028e; s.id.version = 0x0114; s.ff_effects_max = 16;
    snprintf(s.name, sizeof(s.name), "Virtual uinput FF pad");
    if (ioctl(fd, UI_DEV_SETUP, &s) < 0 || ioctl(fd, UI_DEV_CREATE) < 0) return 1;
    logmsg("READY");
    for (;;) {
        struct pollfd p = { .fd = fd, .events = POLLIN };
        if (poll(&p, 1, 5000) <= 0) return 1;
        struct input_event ev;
        if (read(fd, &ev, sizeof(ev)) != (ssize_t)sizeof(ev)) return 1;
        if (ev.type == EV_UINPUT && ev.code == 1) {
            struct uinput_ff_upload up; memset(&up, 0, sizeof(up)); up.request_id = (uint32_t)ev.value;
            if (ioctl(fd, UI_BEGIN_FF_UPLOAD, &up) < 0) return 1;
            uploads++;
            logmsg("BEGIN %u id=%d old_id=%d old_strong=%u old_len=%u strong=%u len=%u",
                   up.request_id, up.effect.id, up.old.id,
                   up.old.u.rumble.strong_magnitude, up.old.replay.length,
                   up.effect.u.rumble.strong_magnitude, up.effect.replay.length);
            if (uploads == 2 && (up.old.id != 0 || up.old.u.rumble.strong_magnitude != 24576 || up.old.replay.length != 100 ||
                                 up.effect.u.rumble.strong_magnitude != 32768 || up.effect.replay.length != 200)) { logmsg("BAD_OLD"); return 1; }
            char c[64]; if (wait_ctl(c, sizeof(c)) != 0) return 1;
            if (ioctl(fd, UI_END_FF_UPLOAD, &up) < 0) return 1;
            logmsg("END %u", up.request_id);

        } else if (ev.type == EV_FF) {
            logmsg("EVFF id=%u value=%d", ev.code, ev.value);
            if (ev.value == 0) { logmsg("DONE"); return 0; }
        }
    }
}