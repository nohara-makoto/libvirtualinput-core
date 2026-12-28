/* SPDX-License-Identifier: MPL-2.0 */
/* P2: libevdev reader on the virtual evdev node. */
#define _GNU_SOURCE
#include <errno.h>
#include <fcntl.h>
#include <libevdev/libevdev.h>
#include <stdio.h>
#include <string.h>
#include <unistd.h>

int main(int argc, char **argv) {
    const char *node = argc > 1 ? argv[1] : "/dev/input/event1000";
    int fd = open(node, O_RDONLY);
    if (fd < 0) {
        perror("open");
        return 1;
    }
    struct libevdev *dev = NULL;
    if (libevdev_new_from_fd(fd, &dev) < 0) {
        fprintf(stderr, "libevdev_new_from_fd failed: %s\n", strerror(errno));
        return 1;
    }
    printf("name=%s vendor=0x%04x product=0x%04x\n", libevdev_get_name(dev),
           libevdev_get_id_vendor(dev), libevdev_get_id_product(dev));
    printf("keys=%d abs=%d\n", libevdev_has_event_type(dev, EV_KEY),
           libevdev_has_event_type(dev, EV_ABS));
    if (!libevdev_has_event_code(dev, EV_KEY, BTN_SOUTH)) {
        fprintf(stderr, "BTN_SOUTH missing\n");
        return 1;
    }
    const struct input_absinfo *abs = libevdev_get_abs_info(dev, ABS_X);
    if (!abs || abs->minimum != -32768 || abs->maximum != 32767) {
        fprintf(stderr, "ABS_X info mismatch\n");
        return 1;
    }
    int events = 0;
    for (int i = 0; i < 8; i++) {
        struct input_event ev;
        int rc = libevdev_next_event(dev, LIBEVDEV_READ_FLAG_NORMAL, &ev);
        if (rc == -EAGAIN) {
            usleep(10000);
            i--;
            continue;
        }
        if (rc < 0) break;
        events++;
    }
    printf("events=%d\n", events);
    libevdev_free(dev);
    if (events < 8) {
        fprintf(stderr, "not enough events\n");
        return 1;
    }
    printf("libevdev ok\n");
    return 0;
}