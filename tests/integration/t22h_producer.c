/* SPDX-License-Identifier: MPL-2.0 */
/* T22h producer: auto-END each upload, no control file. */
#define _GNU_SOURCE
#include <errno.h>
#include <fcntl.h>
#include <linux/input.h>
#include <linux/uinput.h>
#include <poll.h>
#include <stdint.h>
#include <stdio.h>
#include <string.h>
#include <sys/ioctl.h>
#include <unistd.h>

static const char *ctl_path;
static int n;
static int wait_ctl(char *b, size_t n) {
    if (!ctl_path) return -1;
    for (int i = 0; i < 300; i++) { FILE *f = fopen(ctl_path, "r"); if (f) { if (fgets(b, (int)n, f)) { fclose(f); unlink(ctl_path); b[strcspn(b, "\n")] = 0; return 0; } fclose(f); } usleep(10000); }
    return -1;
}
int main(int argc, char **argv) {
    ctl_path = argc > 1 ? argv[1] : NULL;
    int fd = open("/dev/uinput", O_RDWR | O_NONBLOCK);
    if (fd < 0) return 1;
    ioctl(fd, UI_SET_EVBIT, EV_KEY); ioctl(fd, UI_SET_EVBIT, EV_ABS); ioctl(fd, UI_SET_EVBIT, EV_FF);
    ioctl(fd, UI_SET_FFBIT, FF_RUMBLE); ioctl(fd, UI_SET_KEYBIT, BTN_SOUTH);
    struct uinput_abs_setup abs; memset(&abs, 0, sizeof(abs));
    abs.code = ABS_X; abs.absinfo.value = 0; abs.absinfo.minimum = -32768; abs.absinfo.maximum = 32767;
    ioctl(fd, UI_ABS_SETUP, &abs);
    struct uinput_setup s; memset(&s, 0, sizeof(s));
    s.id.bustype = BUS_USB; s.id.vendor = 0x045e; s.id.product = 0x028e; s.id.version = 0x0114; s.ff_effects_max = 16;
    snprintf(s.name, sizeof(s.name), "Virtual uinput FF pad");
    if (ioctl(fd, UI_DEV_SETUP, &s) < 0 || ioctl(fd, UI_DEV_CREATE) < 0) return 1;
    printf("READY\n"); fflush(stdout);
    for (;;) {
        struct pollfd p = { .fd = fd, .events = POLLIN };
        if (poll(&p, 1, 5000) <= 0) return 1;
        struct input_event ev;
        if (read(fd, &ev, sizeof(ev)) != (ssize_t)sizeof(ev)) return 1;
        if (ev.type == EV_UINPUT && ev.code == 1) {
            struct uinput_ff_upload up; memset(&up, 0, sizeof(up)); up.request_id = (uint32_t)ev.value;
            if (ioctl(fd, UI_BEGIN_FF_UPLOAD, &up) < 0) return 1;
            printf("BEGIN %u\n", up.request_id); fflush(stdout);
            char c[64];
            if (wait_ctl(c, sizeof(c)) != 0) return 1;
            if (strcmp(c, "late") == 0) {
                if (ioctl(fd, UI_END_FF_UPLOAD, &up) < 0) {
                    printf("LATE_REJECTED %d\n", errno); fflush(stdout);
                    continue;
                }
                printf("LATE_ACCEPTED 0\n"); fflush(stdout);
                continue;
            }
            if (ioctl(fd, UI_END_FF_UPLOAD, &up) < 0) return 1;
            printf("END %u\n", up.request_id); fflush(stdout);
            n++;
            if (n == 1) { printf("DONE\n"); fflush(stdout); return 0; }
        }
    }
}