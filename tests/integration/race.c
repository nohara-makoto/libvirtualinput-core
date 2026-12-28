/* SPDX-License-Identifier: MPL-2.0 */
/* P1: T31 FD races.  Threads hammer ordinary descriptors while the main
 * thread duplicates and closes a virtual descriptor. */
#define _GNU_SOURCE
#include <errno.h>
#include <fcntl.h>
#include <linux/input.h>
#include <linux/uinput.h>
#include <pthread.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

static int failures;
static volatile int stop;

#define CHECK(cond) do { if (!(cond)) { \
    fprintf(stderr, "FAIL %s:%d: %s (errno=%s)\n", __FILE__, __LINE__, #cond, \
            strerror(errno)); failures++; } } while (0)

static void *worker(void *arg) {
    (void)arg;
    const char *path = "/tmp/vinput-race.txt";
    for (int i = 0; i < 3000 && !stop; i++) {
        int fd = open("/dev/null", O_RDWR);
        if (fd < 0) { failures++; continue; }
        char c = 'x';
        if (write(fd, &c, 1) != 1) failures++;
        if (close(fd) != 0) failures++;

        fd = open(path, O_CREAT | O_RDWR, 0600);
        if (fd < 0) { failures++; continue; }
        if (write(fd, "z", 1) != 1) failures++;
        if (close(fd) != 0) failures++;
    }
    return NULL;
}

int main(void) {
    int ufd = open("/dev/uinput", O_RDWR | O_NONBLOCK);
    CHECK(ufd >= 0);
    if (ufd < 0) return 1;
    CHECK(ioctl(ufd, UI_SET_EVBIT, EV_KEY) == 0);
    CHECK(ioctl(ufd, UI_SET_KEYBIT, BTN_SOUTH) == 0);
    struct uinput_setup setup;
    memset(&setup, 0, sizeof(setup));
    setup.id.bustype = BUS_USB;
    setup.id.vendor = 0x045e;
    setup.id.product = 0x028e;
    setup.id.version = 0x0114;
    snprintf(setup.name, sizeof(setup.name), "Virtual race pad");
    CHECK(ioctl(ufd, UI_DEV_SETUP, &setup) == 0);
    CHECK(ioctl(ufd, UI_DEV_CREATE) == 0);

    int vfd = open("/dev/input/event1000", O_RDONLY | O_NONBLOCK);
    CHECK(vfd >= 0);

    pthread_t th[8];
    for (int i = 0; i < 8; i++)
        CHECK(pthread_create(&th[i], NULL, worker, NULL) == 0);

    for (int i = 0; i < 2000 && !failures; i++) {
        int d = dup(vfd);
        CHECK(d >= 0);
        if (d >= 0) CHECK(close(d) == 0);
        int d2 = fcntl(vfd, F_DUPFD, 300);
        CHECK(d2 >= 300);
        if (d2 >= 300) CHECK(close(d2) == 0);
    }

    stop = 1;
    for (int i = 0; i < 8; i++) pthread_join(th[i], NULL);

    CHECK(close(vfd) == 0);
    ioctl(ufd, UI_DEV_DESTROY);
    CHECK(close(ufd) == 0);
    unlink("/tmp/vinput-race.txt");

    if (failures) {
        fprintf(stderr, "%d failure(s)\n", failures);
        return 1;
    }
    printf("fd race passed\n");
    return 0;
}