/* SPDX-License-Identifier: MPL-2.0 */
/* P6 verification: minimal evdev consumer used to prove amd64 + i386 clients
 * can both read from a single broker.  Reads events from argv[1] for argv[2]
 * seconds and prints the count.  Built for both amd64 and i386. */
#define _GNU_SOURCE
#include <fcntl.h>
#include <linux/input.h>
#include <poll.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>
#include <unistd.h>

static double now_s(void) {
    struct timespec ts;
    clock_gettime(CLOCK_MONOTONIC, &ts);
    return ts.tv_sec + ts.tv_nsec / 1e9;
}

int main(int argc, char **argv) {
    if (argc < 2) {
        fprintf(stderr, "usage: %s <evdev-path> [seconds]\n", argv[0]);
        return 2;
    }
    int secs = (argc > 2) ? atoi(argv[2]) : 2;
    int fd = open(argv[1], O_RDONLY | O_NONBLOCK);
    if (fd < 0) {
        fprintf(stderr, "open %s failed\n", argv[1]);
        return 1;
    }
    long count = 0;
    struct pollfd pfd = { .fd = fd, .events = POLLIN };
    double end = now_s() + secs;
    while (now_s() < end) {
        int r = poll(&pfd, 1, 100);
        if (r > 0) {
            struct input_event ev;
            while (read(fd, &ev, sizeof(ev)) == (ssize_t)sizeof(ev)) count++;
        }
    }
    close(fd);
    printf("events=%ld\n", count);
    return count > 0 ? 0 : 3;
}