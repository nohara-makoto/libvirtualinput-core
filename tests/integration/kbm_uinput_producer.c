/* SPDX-License-Identifier: MPL-2.0 */
/* P4: virtual keyboard and mouse uinput producer for E2E consumer verification. */
#define _GNU_SOURCE
#include <errno.h>
#include <fcntl.h>
#include <linux/input.h>
#include <linux/uinput.h>
#include <stdint.h>
#include <stdio.h>
#include <string.h>
#include <sys/ioctl.h>
#include <unistd.h>

static int make_uinput_dev(const char *name, uint16_t bustype, uint16_t vendor, uint16_t product) {
    int fd = open("/dev/uinput", O_RDWR | O_NONBLOCK);
    if (fd < 0) return -1;
    if (ioctl(fd, UI_SET_EVBIT, EV_KEY) < 0 || ioctl(fd, UI_SET_EVBIT, EV_REL) < 0 || ioctl(fd, UI_SET_EVBIT, EV_SYN) < 0) {
        close(fd);
        return -1;
    }
    if (ioctl(fd, UI_SET_KEYBIT, KEY_A) < 0 || ioctl(fd, UI_SET_KEYBIT, BTN_LEFT) < 0) {
        close(fd);
        return -1;
    }
    if (ioctl(fd, UI_SET_RELBIT, REL_X) < 0 || ioctl(fd, UI_SET_RELBIT, REL_Y) < 0) {
        close(fd);
        return -1;
    }
    struct uinput_setup setup;
    memset(&setup, 0, sizeof(setup));
    setup.id.bustype = bustype;
    setup.id.vendor = vendor;
    setup.id.product = product;
    setup.id.version = 0x0114;
    snprintf(setup.name, sizeof(setup.name), "%s", name);
    if (ioctl(fd, UI_DEV_SETUP, &setup) < 0 || ioctl(fd, UI_DEV_CREATE) < 0) {
        close(fd);
        return -1;
    }
    return fd;
}

static int emit(int fd, uint16_t type, uint16_t code, int32_t value) {
    struct input_event ev;
    memset(&ev, 0, sizeof(ev));
    ev.type = type;
    ev.code = code;
    ev.value = value;
    if (write(fd, &ev, sizeof(ev)) != (ssize_t)sizeof(ev)) return -1;
    struct input_event syn;
  memset(&syn, 0, sizeof(syn));
    syn.type = EV_SYN;
    syn.code = SYN_REPORT;
    if (write(fd, &syn, sizeof(syn)) != (ssize_t)sizeof(syn)) return -1;
    usleep(15000);
    return 0;
}

int main(void) {
    int kfd = make_uinput_dev("Virtual KBM Keyboard", BUS_USB, 0x045e, 0x028e);
    if (kfd < 0) return 1;
    int mfd = make_uinput_dev("Virtual KBM Mouse", BUS_USB, 0x045e, 0x028e);
    if (mfd < 0) {
        close(kfd);
        return 1;
    }
    printf("READY\n");
    fflush(stdout);
    /* Emit continuously so sequentially-started consumers reliably subscribe. */
    for (int i = 0; i < 24; i++) {
        if (emit(kfd, EV_KEY, KEY_A, 1) < 0 || emit(kfd, EV_KEY, KEY_A, 0) < 0) return 1;
        if (emit(mfd, EV_REL, REL_X, 25) < 0 || emit(mfd, EV_REL, REL_Y, -10) < 0) return 1;
        if (emit(mfd, EV_KEY, BTN_LEFT, 1) < 0 || emit(mfd, EV_KEY, BTN_LEFT, 0) < 0) return 1;
    }
    ioctl(kfd, UI_DEV_DESTROY);
    close(kfd);
    ioctl(mfd, UI_DEV_DESTROY);
    close(mfd);
    printf("done\n");
    return 0;
}