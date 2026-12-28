/* SPDX-License-Identifier: MPL-2.0 */
/* Stability producer: fixed 125 Hz x 10 s = 1250 frames, absolute schedule. */
#define _GNU_SOURCE
#include <fcntl.h>
#include <linux/input.h>
#include <linux/uinput.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/ioctl.h>
#include <time.h>
#include <unistd.h>

static double now_ns(void) { struct timespec t; clock_gettime(CLOCK_MONOTONIC, &t); return t.tv_sec * 1e9 + t.tv_nsec; }
int main(int argc, char **argv) {
    int hz = argc > 1 ? atoi(argv[1]) : 125;
    int frames = argc > 2 ? atoi(argv[2]) : 1250;
    const char *go = argc > 3 ? argv[3] : NULL;
    int fd = open("/dev/uinput", O_RDWR | O_NONBLOCK);
    if (fd < 0) return 1;
    ioctl(fd, UI_SET_EVBIT, EV_ABS);
    struct uinput_abs_setup a; memset(&a, 0, sizeof(a));
    a.code = ABS_X; a.absinfo.value = 0; a.absinfo.minimum = 0; a.absinfo.maximum = frames;
    ioctl(fd, UI_ABS_SETUP, &a);
    struct uinput_setup s; memset(&s, 0, sizeof(s));
    s.id.bustype = BUS_USB; s.id.vendor = 0x045e; s.id.product = 0x028e; s.id.version = 0x0114;
    snprintf(s.name, sizeof(s.name), "Virtual stability pad");
    if (ioctl(fd, UI_DEV_SETUP, &s) < 0 || ioctl(fd, UI_DEV_CREATE) < 0) return 1;
    printf("READY\n"); fflush(stdout);
    if (go) {
        for (int i = 0; i < 500; i++) { if (access(go, F_OK) == 0) break; usleep(10000); }
    }
    double period = 1e9 / hz;
    double next = now_ns();
    for (int seq = 0; seq < frames; seq++) {
        struct input_event ev[2]; memset(ev, 0, sizeof(ev));
        ev[0].type = EV_ABS; ev[0].code = ABS_X; ev[0].value = seq;
        ev[1].type = EV_SYN;
        if (write(fd, ev, sizeof(ev)) != (ssize_t)sizeof(ev)) return 1;
        next += period;
        double now = now_ns();
        if (now < next) { struct timespec t = {0, (long)(next - now)}; nanosleep(&t, NULL); }
    }
    printf("SENT %d\n", frames); fflush(stdout);
    close(fd);
    return 0;
}