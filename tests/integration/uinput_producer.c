/* SPDX-License-Identifier: MPL-2.0 */
/* P1 integration producer using the legacy uinput API under the preload. */
#define _GNU_SOURCE
#include <errno.h>
#include <fcntl.h>
#include <linux/input.h>
#include <linux/uinput.h>
#include <stdio.h>
#include <string.h>
#include <unistd.h>

int main(void) {
    int fd = open("/dev/uinput", O_RDWR | O_NONBLOCK);
    if (fd < 0) {
        fprintf(stderr, "uinput open: %s\n", strerror(errno));
        return 1;
    }
    if (ioctl(fd, UI_SET_EVBIT, EV_KEY) < 0 || ioctl(fd, UI_SET_EVBIT, EV_ABS) < 0) {
        fprintf(stderr, "UI_SET_EVBIT: %s\n", strerror(errno));
        return 1;
    }
    if (ioctl(fd, UI_SET_KEYBIT, BTN_SOUTH) < 0) {
        fprintf(stderr, "UI_SET_KEYBIT: %s\n", strerror(errno));
        return 1;
    }
    struct uinput_abs_setup abs;
    memset(&abs, 0, sizeof(abs));
    abs.code = ABS_X;
    abs.absinfo.value = 0;
    abs.absinfo.minimum = -32768;
    abs.absinfo.maximum = 32767;
    if (ioctl(fd, UI_ABS_SETUP, &abs) < 0) {
        fprintf(stderr, "UI_ABS_SETUP: %s\n", strerror(errno));
        return 1;
    }
    struct uinput_setup setup;
    memset(&setup, 0, sizeof(setup));
    setup.id.bustype = BUS_USB;
    setup.id.vendor = 0x045e;
    setup.id.product = 0x028e;
    setup.id.version = 0x0114;
    snprintf(setup.name, sizeof(setup.name), "Virtual uinput test pad");
    if (ioctl(fd, UI_DEV_SETUP, &setup) < 0) {
        fprintf(stderr, "UI_DEV_SETUP: %s\n", strerror(errno));
        return 1;
    }
    if (ioctl(fd, UI_DEV_CREATE) < 0) {
        fprintf(stderr, "UI_DEV_CREATE: %s\n", strerror(errno));
        return 1;
    }
    printf("ready\n");
    fflush(stdout);
    for (int i = 0; i < 20; i++) {
        struct input_event ev[3];
        memset(ev, 0, sizeof(ev));
        ev[0].type = EV_KEY;
        ev[0].code = BTN_SOUTH;
        ev[0].value = (i % 2) ? 0 : 1;
        ev[1].type = EV_ABS;
        ev[1].code = ABS_X;
        ev[1].value = (i % 2) ? 16384 : -16384;
        ev[2].type = EV_SYN;
        ev[2].code = SYN_REPORT;
        if (write(fd, ev, sizeof(ev)) != (ssize_t)sizeof(ev)) {
            fprintf(stderr, "write: %s\n", strerror(errno));
            return 1;
        }
        usleep(50 * 1000);
    }
    if (ioctl(fd, UI_DEV_DESTROY) < 0) {
        fprintf(stderr, "UI_DEV_DESTROY: %s\n", strerror(errno));
        return 1;
    }
    close(fd);
    printf("done\n");
    return 0;
}