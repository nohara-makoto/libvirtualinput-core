/* SPDX-License-Identifier: MPL-2.0 */
#define _GNU_SOURCE
#include <errno.h>
#include <fcntl.h>
#include <linux/input.h>
#include <linux/uinput.h>
#include <stdio.h>
#include <string.h>
#include <sys/ioctl.h>
#include <unistd.h>
int main(void) {
    int fd = open("/dev/uinput", O_RDWR | O_NONBLOCK);
    if (fd < 0) return 1;
    ioctl(fd, UI_SET_EVBIT, EV_KEY);
    ioctl(fd, UI_SET_KEYBIT, KEY_A);
    struct uinput_setup s; memset(&s, 0, sizeof(s));
    s.id.bustype = BUS_USB; s.id.vendor = 0x045e; s.id.product = 0x028e; s.id.version = 0x0114;
    snprintf(s.name, sizeof(s.name), "kbd");
    ioctl(fd, UI_DEV_SETUP, &s);
    if (ioctl(fd, UI_DEV_CREATE) != 0) return 1;
    close(fd);
    printf("policy ok\n"); return 0;
}
