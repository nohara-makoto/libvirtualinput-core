/* SPDX-License-Identifier: MPL-2.0 */
/* P1: nonblocking, FD duplication and ABI transparency.
 * Run with VINPUT_ROLE=both under the preload. */
#define _GNU_SOURCE
#include <errno.h>
#include <fcntl.h>
#include <linux/input.h>
#include <linux/uinput.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/ioctl.h>
#include <unistd.h>

static int failures;

#define CHECK(cond) do { if (!(cond)) { \
    fprintf(stderr, "FAIL %s:%d: %s (errno=%s)\n", __FILE__, __LINE__, #cond, \
            strerror(errno)); failures++; } } while (0)

static int make_uinput(void) {
    int fd = open("/dev/uinput", O_RDWR | O_NONBLOCK);
    if (fd < 0) return -1;
    if (ioctl(fd, UI_SET_EVBIT, EV_KEY) < 0) return -1;
    if (ioctl(fd, UI_SET_KEYBIT, BTN_SOUTH) < 0) return -1;
    struct uinput_setup setup;
    memset(&setup, 0, sizeof(setup));
    setup.id.bustype = BUS_USB;
    setup.id.vendor = 0x045e;
    setup.id.product = 0x028e;
    setup.id.version = 0x0114;
    snprintf(setup.name, sizeof(setup.name), "Virtual fd ops pad");
    if (ioctl(fd, UI_DEV_SETUP, &setup) < 0) return -1;
    if (ioctl(fd, UI_DEV_CREATE) < 0) return -1;
    return fd;
}

static ssize_t read_ev(int fd, struct input_event *ev) {
    for (int i = 0; i < 200; i++) {
        ssize_t n = read(fd, ev, sizeof(*ev));
        if (n == (ssize_t)sizeof(*ev)) return n;
        if (n < 0 && (errno == EAGAIN || errno == EWOULDBLOCK)) {
            usleep(5000);
            continue;
        }
        return n;
    }
    errno = EAGAIN;
    return -1;
}

static void emit(int ufd) {
    static int level = 0; /* alternate press/release so each emit is a transition */
    struct input_event ev[2];
    memset(ev, 0, sizeof(ev));
    ev[0].type = EV_KEY;
    ev[0].code = BTN_SOUTH;
    ev[0].value = level ? 0 : 1;
    level = !level;
    ev[1].type = EV_SYN;
    if (write(ufd, ev, sizeof(ev)) != (ssize_t)sizeof(ev)) {
        fprintf(stderr, "emit write: %s\n", strerror(errno));
        failures++;
    }
}

int main(void) {
    int ufd = make_uinput();
    CHECK(ufd >= 0);
    if (ufd < 0) return 1;

    int fd = open("/dev/input/event1000", O_RDONLY | O_NONBLOCK);
    CHECK(fd >= 0);
    if (fd < 0) return 1;

    /* T06: nonblocking read with no data. */
    emit(ufd);
    struct input_event ev;
    ssize_t n = read_ev(fd, &ev);
    CHECK(n == (ssize_t)sizeof(ev));
    n = read_ev(fd, &ev); /* SYN_REPORT */
    CHECK(n == (ssize_t)sizeof(ev));
    errno = 0;
    n = read_ev(fd, &ev);
    CHECK(n < 0 && (errno == EAGAIN || errno == EWOULDBLOCK));

    /* T07: dup shares the open file description. */
    int dupfd = dup(fd);
    CHECK(dupfd >= 0);
    emit(ufd);
    n = read_ev(dupfd, &ev);
    CHECK(n == (ssize_t)sizeof(ev));
    CHECK(close(fd) == 0);
    emit(ufd);
    n = read_ev(dupfd, &ev);
    CHECK(n == (ssize_t)sizeof(ev));
    CHECK(close(dupfd) == 0);

    /* dup2 / dup3 / fcntl(F_DUPFD). */
    int a = open("/dev/input/event1000", O_RDONLY | O_NONBLOCK);
    CHECK(a >= 0);
    int b = dup2(a, 200);
    CHECK(b == 200);
    emit(ufd);
    n = read_ev(b, &ev);
    CHECK(n == (ssize_t)sizeof(ev));
    int c = fcntl(a, F_DUPFD, 201);
    CHECK(c >= 201);
    emit(ufd);
    n = read_ev(c, &ev);
    CHECK(n == (ssize_t)sizeof(ev));
    CHECK(close(a) == 0);
    CHECK(close(b) == 0);
    CHECK(close(c) == 0);

    /* T30: unknown ioctl/fcntl on a virtual fd. */
    int v = open("/dev/input/event1000", O_RDONLY | O_NONBLOCK);
    CHECK(v >= 0);
    errno = 0;
    CHECK(ioctl(v, 0xdeadbeefUL, &ev) < 0 && errno == ENOTTY);
    errno = 0;
    CHECK(fcntl(v, 0xdead, 0) < 0);
    CHECK(close(v) == 0);

    /* T30: unknown ioctl/fcntl on a real fd must reach the kernel. */
    int nullfd = open("/dev/null", O_RDWR);
    CHECK(nullfd >= 0);
    errno = 0;
    CHECK(ioctl(nullfd, 0xdeadbeefUL, &ev) < 0 && errno == ENOTTY);
    errno = 0;
    CHECK(fcntl(nullfd, 0xdead, 0) < 0);
    CHECK(close(nullfd) == 0);

    /* T09: ordinary read/write passthrough. */
    const char *path = "/tmp/vinput-fdops.txt";
    int w = open(path, O_CREAT | O_RDWR | O_TRUNC, 0600);
    CHECK(w >= 0);
    CHECK(write(w, "plain", 5) == 5);
    CHECK(close(w) == 0);
    int r = open(path, O_RDONLY);
    CHECK(r >= 0);
    char buf[8] = {0};
    CHECK(read(r, buf, 5) == 5);
    CHECK(strcmp(buf, "plain") == 0);
    CHECK(close(r) == 0);
    unlink(path);

    ioctl(ufd, UI_DEV_DESTROY);
    close(ufd);

    if (failures) {
        fprintf(stderr, "%d failure(s)\n", failures);
        return 1;
    }
    printf("fd ops passed\n");
    return 0;
}