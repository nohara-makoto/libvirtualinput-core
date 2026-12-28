/* SPDX-License-Identifier: MPL-2.0 */
/* T22l producer: auto upload/erase handshake, ff_effects_max=10. */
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

int main(void) {
    int fd = open("/dev/uinput", O_RDWR | O_NONBLOCK);
    if (fd < 0) return 1;
    ioctl(fd, UI_SET_EVBIT, EV_KEY); ioctl(fd, UI_SET_EVBIT, EV_FF);
    ioctl(fd, UI_SET_FFBIT, FF_RUMBLE); ioctl(fd, UI_SET_KEYBIT, BTN_SOUTH);
    struct uinput_setup s; memset(&s, 0, sizeof(s));
    s.id.bustype = BUS_USB; s.id.vendor = 0x045e; s.id.product = 0x028e; s.id.version = 0x0114; s.ff_effects_max = 10;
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
            usleep(50000);
            if (ioctl(fd, UI_END_FF_UPLOAD, &up) < 0) return 1;
            printf("END %u\n", up.request_id); fflush(stdout);
        } else if (ev.type == EV_UINPUT && ev.code == 2) {
            struct uinput_ff_erase er; memset(&er, 0, sizeof(er)); er.request_id = (uint32_t)ev.value;
            if (ioctl(fd, UI_BEGIN_FF_ERASE, &er) < 0) return 1;
            printf("BEGIN_ERASE %u\n", er.request_id); fflush(stdout);
            usleep(50000);
            er.retval = 0;
            if (ioctl(fd, UI_END_FF_ERASE, &er) < 0) return 1;
            printf("END_ERASE %u\n", er.request_id); fflush(stdout);
        }
    }
}