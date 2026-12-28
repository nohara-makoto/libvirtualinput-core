/* SPDX-License-Identifier: MPL-2.0 */
/* P1: T29/T36 ordinary-I/O microbenchmark.  Prints ns/op for each case. */
#define _GNU_SOURCE
#include <fcntl.h>
#include <poll.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/ioctl.h>
#include <sys/socket.h>
#include <sys/stat.h>
#include <time.h>
#include <unistd.h>

static double now_ns(void) {
    struct timespec ts;
    clock_gettime(CLOCK_MONOTONIC, &ts);
    return (double)ts.tv_sec * 1e9 + (double)ts.tv_nsec;
}

static double bench(int iters, double (*fn)(void *), void *arg) {
    fn(arg); /* warmup */
    double best = 1e30;
    for (int r = 0; r < 5; r++) {
        double t0 = now_ns();
        for (int i = 0; i < iters; i++) fn(arg);
        double dt = (now_ns() - t0) / iters;
        if (dt < best) best = dt;
    }
    return best;
}

static double b_open(void *p) {
    (void)p;
    int fd = open("/tmp/vinput-bench.txt", O_CREAT | O_RDWR, 0600);
    if (fd >= 0) close(fd);
    return 0;
}

static double b_stat(void *p) {
    (void)p;
    struct stat st;
    stat("/tmp/vinput-bench.txt", &st);
    return 0;
}

static double b_read(void *p) {
    (void)p;
    char buf[64];
    int fd = open("/tmp/vinput-bench.txt", O_RDONLY);
    if (fd >= 0) { read(fd, buf, sizeof(buf)); close(fd); }
    return 0;
}

static double b_write(void *p) {
    (void)p;
    int fd = open("/tmp/vinput-bench.txt", O_WRONLY);
    if (fd >= 0) { write(fd, "x", 1); close(fd); }
    return 0;
}

static double b_pipe(void *p) {
    (void)p;
    int fds[2];
    if (pipe(fds) == 0) { close(fds[0]); close(fds[1]); }
    return 0;
}

static double b_ioctl(void *p) {
    (void)p;
    int fd = open("/dev/null", O_RDWR);
    if (fd >= 0) { ioctl(fd, 0xdeadbeefUL, 0); close(fd); }
    return 0;
}

static double b_poll(void *p) {
    (void)p;
    struct pollfd pfd;
    pfd.fd = 0;
    pfd.events = 0;
    poll(&pfd, 1, 0);
    return 0;
}

int main(int argc, char **argv) {
    int iters = argc > 1 ? atoi(argv[1]) : 20000;
    int vfd = -1;
    if (getenv("VINPUT_BENCH_VFD")) { vfd = open("/dev/input/event1000", O_RDONLY); if (vfd < 0) return 1; }
    FILE *f = fopen("/tmp/vinput-bench.txt", "w");
    if (f) { fputs("bench", f); fclose(f); }
    printf("open %.1f\n", bench(iters, b_open, NULL));
    printf("stat %.1f\n", bench(iters, b_stat, NULL));
    printf("read %.1f\n", bench(iters, b_read, NULL));
    printf("write %.1f\n", bench(iters, b_write, NULL));
    printf("pipe %.1f\n", bench(iters, b_pipe, NULL));
    printf("ioctl %.1f\n", bench(iters, b_ioctl, NULL));
    printf("poll %.1f\n", bench(iters, b_poll, NULL));
    unlink("/tmp/vinput-bench.txt");
    if (vfd >= 0) close(vfd);
    return 0;
}