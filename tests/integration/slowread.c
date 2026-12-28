/* SPDX-License-Identifier: MPL-2.0 */
/* P1: T12 slow reader.  Sleeps while the producer floods the device, then
 * drains and reports whether an overflow marker arrived. */
#define _GNU_SOURCE
#include <errno.h>
#include <fcntl.h>
#include <linux/input.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

int main(int argc, char **argv) {
    const char *node = argc > 1 ? argv[1] : "/dev/input/event1000";
    int sleep_ms = argc > 2 ? atoi(argv[2]) : 8000;
    int fd = open(node, O_RDONLY | O_NONBLOCK);
    if (fd < 0) {
        fprintf(stderr, "open %s: %s\n", node, strerror(errno));
        return 1;
    }
    usleep(sleep_ms * 1000);
    int events = 0, dropped = 0, idle = 0;
    for (int i = 0; i < 2000; i++) {
        struct input_event ev;
        ssize_t n = read(fd, &ev, sizeof(ev));
        if (n < 0) {
            if (errno == EAGAIN || errno == EWOULDBLOCK) {
                if (++idle > 200) break;
                usleep(10000);
                continue;
            }
            break;
        }
        idle = 0;
        if (n != (ssize_t)sizeof(ev)) break;
        events++;
        if (ev.type == EV_SYN && ev.code == SYN_DROPPED) dropped = 1;
    }
    close(fd);
    printf("events=%d dropped=%d\n", events, dropped);
    return dropped ? 0 : 1;
}