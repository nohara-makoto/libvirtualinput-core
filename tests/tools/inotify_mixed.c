/* SPDX-License-Identifier: MPL-2.0 */
/* P2: mixed real-directory + virtual /dev/input inotify on one fd. */
#define _GNU_SOURCE
#include <errno.h>
#include <fcntl.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/inotify.h>
#include <sys/wait.h>
#include <unistd.h>

int main(int argc, char **argv) {
    const char *producer = argc > 1 ? argv[1] : "producer";
    char dir[] = "/tmp/vi-mixed-XXXXXX";
    char *d = mkdtemp(dir);
    if (!d) return 1;
    int fd = inotify_init1(0);
    if (fd < 0) return 1;
    if (inotify_add_watch(fd, d, IN_CREATE) < 0) return 1;
    if (inotify_add_watch(fd, "/dev/input", IN_CREATE) < 0) return 1;

    pid_t pid = fork();
    if (pid == 0) {
        execl(producer, producer, "40", (char *)NULL);
        _exit(127);
    }
    usleep(200 * 1000);
    char path[256];
    snprintf(path, sizeof(path), "%s/realfile", d);
    int w = open(path, O_CREAT | O_WRONLY, 0600);
    if (w >= 0) close(w);

    int real = 0, virt = 0;
    for (int i = 0; i < 20 && !(real && virt); i++) {
        char buf[4096];
        ssize_t n = read(fd, buf, sizeof(buf));
        if (n <= 0) break;
        for (char *p = buf; p < buf + n;) {
            struct inotify_event *ev = (struct inotify_event *)p;
            const char *name = ev->len ? ev->name : "";
            if (strstr(name, "realfile")) real = 1;
            if (strstr(name, "event1")) virt = 1;
            p += sizeof(*ev) + ev->len;
        }
    }
    close(fd);
    kill(pid, SIGTERM);
    waitpid(pid, NULL, 0);
    unlink(path);
    rmdir(d);
    if (real && virt) {
        printf("mixed ok real=%d virt=%d\n", real, virt);
        return 0;
    }
    fprintf(stderr, "mixed failed real=%d virt=%d\n", real, virt);
    return 1;
}