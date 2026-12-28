// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.
//
// Minimal joydev reader for the P0 legacy-IPC baseline.  It opens a joydev
// node, prints the identity the interposer reports, and reads a fixed number
// of js_event records.  Run it under the extracted interposer's LD_PRELOAD:
//
//   SELKIES_JS_SOCKET_PATH=/tmp/vinput-legacy ./jsread /dev/input/js0 24
//
// Exit status: 0 on success, 1 on usage/open/ioctl/read failure.

#include <errno.h>
#include <fcntl.h>
#include <linux/joystick.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

int main(int argc, char **argv) {
    if (argc < 2 || argc > 3) {
        fprintf(stderr, "usage: %s NODE [COUNT]\n", argv[0]);
        return 1;
    }
    const char *node = argv[1];
    long count = argc == 3 ? strtol(argv[2], NULL, 10) : 8;
    if (count <= 0) count = 8;

    int fd = open(node, O_RDONLY);
    if (fd < 0) {
        fprintf(stderr, "open %s: %s\n", node, strerror(errno));
        return 1;
    }

    char name[128] = {0};
    if (ioctl(fd, JSIOCGNAME(sizeof(name)), name) < 0) {
        fprintf(stderr, "JSIOCGNAME: %s\n", strerror(errno));
        close(fd);
        return 1;
    }
    __u8 axes = 0, buttons = 0;
    if (ioctl(fd, JSIOCGAXES, &axes) < 0 || ioctl(fd, JSIOCGBUTTONS, &buttons) < 0) {
        fprintf(stderr, "JSIOCGAXES/JSIOCGBUTTONS: %s\n", strerror(errno));
        close(fd);
        return 1;
    }
    printf("name=%s axes=%u buttons=%u\n", name, axes, buttons);

    for (long i = 0; i < count; i++) {
        struct js_event event;
        ssize_t got = read(fd, &event, sizeof(event));
        if (got != (ssize_t)sizeof(event)) {
            fprintf(stderr, "read: got %zd, errno=%s\n", got, strerror(errno));
            close(fd);
            return 1;
        }
        printf("event type=0x%02x number=%u value=%d time=%u\n", event.type,
               event.number, event.value, event.time);
    }

    close(fd);
    return 0;
}