// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.
//
// Minimal evdev reader for the P0 legacy-IPC baseline.  Companion to
// jsread.c; it exercises the interposer's evdev path (EVIOCG* plus the
// 24/16-byte input_event stream) without depending on evtest.
//
//   SELKIES_JS_SOCKET_PATH=/tmp/vinput-legacy ./evread /dev/input/event1000 8
//
// Exit status: 0 on success, 1 on usage/open/ioctl/read failure.

#include <errno.h>
#include <fcntl.h>
#include <linux/input.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

int main(int argc, char **argv) {
    setvbuf(stdout, NULL, _IOLBF, 0);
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
    if (ioctl(fd, EVIOCGNAME(sizeof(name)), name) < 0) {
        fprintf(stderr, "EVIOCGNAME: %s\n", strerror(errno));
        close(fd);
        return 1;
    }
    struct input_id id;
    if (ioctl(fd, EVIOCGID, &id) < 0) {
        fprintf(stderr, "EVIOCGID: %s\n", strerror(errno));
        close(fd);
        return 1;
    }
    printf("name=%s bustype=0x%04x vendor=0x%04x product=0x%04x version=0x%04x\n",
           name, id.bustype, id.vendor, id.product, id.version);

    for (long i = 0; i < count; i++) {
        struct input_event event;
        ssize_t got = read(fd, &event, sizeof(event));
        if (got != (ssize_t)sizeof(event)) {
            fprintf(stderr, "read: got %zd, errno=%s\n", got, strerror(errno));
            close(fd);
            return 1;
        }
        printf("event type=%u code=%u value=%d\n", event.type, event.code,
               event.value);
    }

    close(fd);
    return 0;
}