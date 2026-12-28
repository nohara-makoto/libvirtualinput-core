/* SPDX-License-Identifier: MPL-2.0 */
/* P10 Stage 3c: UHID virtual FD ownership.
 *
 * Verifies that close() actually closes the public FD (not just the shared
 * vfd refcount), that dup'd FDs keep the session alive, that dup2(fd,fd) is a
 * no-op, that dup3/F_DUPFD_CLOEXEC work, that FD_CLOEXEC is per-FD, and that
 * the process FD count returns to baseline after the last close (no leak).
 */
#define _GNU_SOURCE
#include <linux/uhid.h>
#include <fcntl.h>
#include <stdio.h>
#include <string.h>
#include <unistd.h>
#include <errno.h>
#include <dirent.h>

static int fd_count(void) {
    DIR *d = opendir("/proc/self/fd");
    if (!d) return -1;
    int n = 0;
    struct dirent *e;
    while ((e = readdir(d))) if (e->d_name[0] != '.') n++;
    closedir(d);
    return n;
}

static int input2_ok(int fd) {
    struct uhid_event ev;
    memset(&ev, 0, sizeof(ev));
    ev.type = UHID_INPUT2;
    ev.u.input2.size = 4;
    ev.u.input2.data[0] = 1;
    return write(fd, &ev, sizeof(ev)) == (ssize_t)sizeof(ev);
}

static int create(int fd) {
    static const unsigned char rdesc[] = {
        0x05, 0x01, 0x09, 0x02, 0xa1, 0x01, 0x09, 0x01, 0xa1, 0x00,
        0x05, 0x01, 0x09, 0x30, 0x09, 0x31, 0x15, 0x81, 0x25, 0x7f,
        0x75, 0x08, 0x95, 0x02, 0x81, 0x02, 0xc0, 0xc0,
    };
    struct uhid_event ev;
    memset(&ev, 0, sizeof(ev));
    ev.type = UHID_CREATE2;
    snprintf((char *)ev.u.create2.name, sizeof(ev.u.create2.name), "FD UHID");
    ev.u.create2.rd_size = (unsigned short)sizeof(rdesc);
    memcpy(ev.u.create2.rd_data, rdesc, sizeof(rdesc));
    if (write(fd, &ev, sizeof(ev)) < 0) return -1;
    for (int i = 0; i < 300; i++) {
        struct uhid_event e2;
        if (read(fd, &e2, sizeof(e2)) >= 4) return 0;
        usleep(10 * 1000);
    }
    return -1;
}

int main(void) {
    int base = fd_count();
    int fd = open("/dev/uhid", O_RDWR | O_NONBLOCK);
    if (fd < 0) { fprintf(stderr, "open: %s\n", strerror(errno)); return 1; }
    if (create(fd) != 0) { fprintf(stderr, "create failed\n"); return 1; }

    /* dup: close(original) must EBADF the original and keep the dup alive. */
    int fd2 = dup(fd);
    if (fd2 < 0) { fprintf(stderr, "dup\n"); return 1; }
    close(fd);
    if (fcntl(fd, F_GETFD) != -1 || errno != EBADF) {
        fprintf(stderr, "original FD not closed after close (F_GETFD=%d)\n", fcntl(fd, F_GETFD));
        return 1;
    }
    if (!input2_ok(fd2)) { fprintf(stderr, "session died after close(original)\n"); return 1; }

    /* dup2(fd,fd) must be a no-op (refcount unchanged). */
    if (dup2(fd2, fd2) != fd2) { fprintf(stderr, "dup2(fd,fd)\n"); return 1; }
    close(fd2);
    if (fcntl(fd2, F_GETFD) != -1 || errno != EBADF) {
        fprintf(stderr, "dup2(fd,fd) leaked a reference (FD still open)\n");
        return 1;
    }

    /* dup3 + F_DUPFD_CLOEXEC, per-FD cloexec. */
    int fd3 = open("/dev/uhid", O_RDWR | O_NONBLOCK);
    if (fd3 < 0 || create(fd3) != 0) { fprintf(stderr, "reopen\n"); return 1; }
    int a = fcntl(fd3, F_DUPFD, 400);
    int b = fcntl(fd3, F_DUPFD_CLOEXEC, 500);
    if (a < 0 || b < 0) { fprintf(stderr, "F_DUPFD\n"); return 1; }
    if ((fcntl(a, F_GETFD) & FD_CLOEXEC) != 0) { fprintf(stderr, "a should not be cloexec\n"); return 1; }
    if ((fcntl(b, F_GETFD) & FD_CLOEXEC) == 0) { fprintf(stderr, "b should be cloexec\n"); return 1; }
    int c = dup3(fd3, 600, O_CLOEXEC);
    if (c < 0 || (fcntl(c, F_GETFD) & FD_CLOEXEC) == 0) { fprintf(stderr, "dup3 cloexec\n"); return 1; }
    if (!input2_ok(b)) { fprintf(stderr, "session died (dup3 path)\n"); return 1; }

    close(fd3); close(a); close(b); close(c);

    /* After all closes the process FD count must return to baseline. */
    int now = fd_count();
    if (now != base) {
        fprintf(stderr, "FD leak: base=%d now=%d\n", base, now);
        return 1;
    }
    printf("fd ok (base=%d)\n", base);
    return 0;
}