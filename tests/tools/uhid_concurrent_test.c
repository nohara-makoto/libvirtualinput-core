/* SPDX-License-Identifier: MPL-2.0 */
/* P10 Stage 3c: concurrent write serialization on dup'd UHID FDs.
 *
 * One session is opened and dup()'d so several threads share the same
 * `struct vfd` (and therefore the same control connection and next_id).
 * Half the threads issue INPUT2 (must succeed, write returns 6); half issue
 * CREATE2 while the device is already created (must fail with EALREADY).
 * Because the two outcomes are distinguishable, any interleaved request/reply
 * on the shared control socket (the pre-fix behaviour) makes a thread observe
 * the wrong result.  With per-vfd RPC serialization every thread sees its own
 * expected outcome.
 */
#define _GNU_SOURCE
#include <linux/uhid.h>
#include <fcntl.h>
#include <pthread.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>
#include <errno.h>

static int g_iters = 400;
static int g_bad;
static int *g_fds;
static pthread_mutex_t g_bad_lock = PTHREAD_MUTEX_INITIALIZER;

static void *worker(void *arg) {
    long idx = (long)arg;
    int is_create = (int)(idx & 1);
    int fd = g_fds[idx];
    int printed = 0;
    for (int i = 0; i < g_iters; i++) {
        int bad = 0;
        if (!is_create) {
            struct uhid_event ev;
            memset(&ev, 0, sizeof(ev));
            ev.type = UHID_INPUT2;
            ev.u.input2.size = 4;
            ev.u.input2.data[0] = 1; ev.u.input2.data[1] = 2;
            ev.u.input2.data[2] = 3; ev.u.input2.data[3] = 4;
            errno = 0;
            ssize_t r = write(fd, &ev, sizeof(ev));
            if (r != (ssize_t)sizeof(ev)) { bad = 1; if (!printed) { fprintf(stderr, "INPUT2 bad r=%zd errno=%d\n", r, errno); printed = 1; } }
        } else {
            struct uhid_event ev;
            memset(&ev, 0, sizeof(ev));
            ev.type = UHID_CREATE2;
            errno = 0;
            ssize_t r = write(fd, &ev, sizeof(ev));
            if (r != -1 || errno != EALREADY) { bad = 1; if (!printed) { fprintf(stderr, "CREATE2 bad r=%zd errno=%d\n", r, errno); printed = 1; } }
        }
        if (bad) {
            pthread_mutex_lock(&g_bad_lock);
            g_bad++;
            pthread_mutex_unlock(&g_bad_lock);
        }
    }
    return NULL;
}

int main(int argc, char **argv) {
    if (argc > 1) g_iters = atoi(argv[1]);
    const int T = 8;
    int fd = open("/dev/uhid", O_RDWR | O_NONBLOCK);
    if (fd < 0) { fprintf(stderr, "open uhid: %s\n", strerror(errno)); return 1; }

    /* Create the device so the concurrent CREATE2 calls deterministically
     * return EALREADY and INPUT2 calls succeed. */
    static const unsigned char rdesc[] = {
        0x05, 0x01, 0x09, 0x02, 0xa1, 0x01, 0x09, 0x01, 0xa1, 0x00,
        0x05, 0x01, 0x09, 0x30, 0x09, 0x31, 0x15, 0x81, 0x25, 0x7f,
        0x75, 0x08, 0x95, 0x02, 0x81, 0x02, 0xc0, 0xc0,
    };
    struct uhid_event ev;
    memset(&ev, 0, sizeof(ev));
    ev.type = UHID_CREATE2;
    snprintf((char *)ev.u.create2.name, sizeof(ev.u.create2.name), "Concurrent");
    ev.u.create2.rd_size = (unsigned short)sizeof(rdesc);
    memcpy(ev.u.create2.rd_data, rdesc, sizeof(rdesc));
    if (write(fd, &ev, sizeof(ev)) < 0) { fprintf(stderr, "CREATE2 fail\n"); return 1; }
    /* Drain START. */
    for (int i = 0; i < 300; i++) {
        struct uhid_event e2;
        ssize_t n = read(fd, &e2, sizeof(e2));
        if (n >= 4) break;
        usleep(10 * 1000);
    }

    g_fds = calloc((size_t)T, sizeof(int));
    g_fds[0] = fd;
    for (int i = 1; i < T; i++) {
        g_fds[i] = dup(fd);
        if (g_fds[i] < 0) { fprintf(stderr, "dup fail\n"); return 1; }
    }

    pthread_t th[8];
    for (long i = 0; i < T; i++) pthread_create(&th[i], NULL, worker, (void *)i);
    for (int i = 0; i < T; i++) pthread_join(th[i], NULL);

    printf("bad=%d iters=%d threads=%d\n", g_bad, g_iters, T);
    if (g_bad != 0) { fprintf(stderr, "concurrent mismatches\n"); return 1; }
    printf("concurrent ok\n");
    return 0;
}