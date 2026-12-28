/* SPDX-License-Identifier: MPL-2.0 */
/* P2: inotify on /dev/input.  Waits for IN_CREATE then IN_DELETE. */
#define _GNU_SOURCE
#include <errno.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/inotify.h>
#include <unistd.h>

int main(int argc, char **argv) {
    int want_create = argc > 1 && strcmp(argv[1], "create") == 0;
    int fd = inotify_init1(0);
    if (fd < 0) {
        perror("inotify_init1");
        return 1;
    }
    int wd = inotify_add_watch(fd, "/dev/input", IN_CREATE | IN_DELETE);
    if (wd < 0) {
        perror("inotify_add_watch");
        return 1;
    }
    printf("watching\n");
    fflush(stdout);

    for (int i = 0; i < 4; i++) {
        char buf[4096];
        ssize_t n = read(fd, buf, sizeof(buf));
        if (n <= 0) {
            perror("read");
            return 1;
        }
        for (char *p = buf; p < buf + n;) {
            struct inotify_event *ev = (struct inotify_event *)p;
            const char *name = ev->len ? ev->name : "";
            printf("event mask=0x%x name=%s\n", ev->mask, name);
            if (want_create && (ev->mask & IN_CREATE) && strstr(name, "event1")) {
                close(fd);
                printf("inotify create ok\n");
                return 0;
            }
            if (!want_create && (ev->mask & IN_DELETE) && strstr(name, "event1")) {
                close(fd);
                printf("inotify delete ok\n");
                return 0;
            }
            p += sizeof(*ev) + ev->len;
        }
    }
    close(fd);
    fprintf(stderr, "timeout waiting for event\n");
    return 1;
}