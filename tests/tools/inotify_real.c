/* SPDX-License-Identifier: MPL-2.0 */
/* P2: real inotify (no virtual watch) under the preload. */
#define _GNU_SOURCE
#include <fcntl.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/inotify.h>
#include <unistd.h>

int main(void) {
    char dir[] = "/tmp/vi-real-XXXXXX";
    char *d = mkdtemp(dir);
    if (!d) return 1;
    int fd = inotify_init1(0);
    if (fd < 0) return 1;
    if (inotify_add_watch(fd, d, IN_CREATE) < 0) return 1;
    char path[256];
    snprintf(path, sizeof(path), "%s/f", d);
    int w = open(path, O_CREAT | O_WRONLY, 0600);
    if (w >= 0) close(w);
    int found = 0;
    for (int i = 0; i < 10 && !found; i++) {
        char buf[1024];
        ssize_t n = read(fd, buf, sizeof(buf));
        if (n <= 0) break;
        for (char *p = buf; p < buf + n;) {
            struct inotify_event *ev = (struct inotify_event *)p;
            if (ev->len && strstr(ev->name, "f")) found = 1;
            p += sizeof(*ev) + ev->len;
        }
    }
    close(fd);
    unlink(path);
    rmdir(d);
    if (!found) { fprintf(stderr, "real inotify failed\n"); return 1; }
    printf("real inotify ok\n");
    return 0;
}