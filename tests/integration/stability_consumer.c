/* SPDX-License-Identifier: MPL-2.0 */
/* Stability consumer: fixed frame count, sequence/latency validation. */
#define _GNU_SOURCE
#include <errno.h>
#include <fcntl.h>
#include <linux/input.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>
#include <unistd.h>

static double now_ns(void) { struct timespec t; clock_gettime(CLOCK_MONOTONIC, &t); return t.tv_sec * 1e9 + t.tv_nsec; }
static int cmp(const void *a, const void *b) { double x = *(double*)a, y = *(double*)b; return (x > y) - (x < y); }
int main(int argc, char **argv) {
    const char *node = argc > 1 ? argv[1] : "/dev/input/event1000";
    int frames = argc > 2 ? atoi(argv[2]) : 1250;
    const char *go = argc > 3 ? argv[3] : NULL;
    int fd = open(node, O_RDONLY | O_NONBLOCK);
    if (fd < 0) return 1;
    if (go) { FILE *f = fopen(go, "w"); if (f) { fputs("go", f); fclose(f); } }
    int expected = 0, missing = 0, dup = 0, n = 0, idle = 0;
    double *lat = calloc(frames > 0 ? frames : 1, sizeof(double));
    if (!lat) return 1;
    while (n < frames) {
        struct input_event ev;
        ssize_t r = read(fd, &ev, sizeof(ev));
        if (r < 0 && (errno == EAGAIN || errno == EWOULDBLOCK)) {
            if (++idle > 3000) break;
            usleep(1000);
            continue;
        }
        if (r != (ssize_t)sizeof(ev)) break;
        idle = 0;
        if (ev.type == EV_SYN) continue;
        double l = now_ns() - (double)ev.time.tv_sec * 1e9 - (double)ev.time.tv_usec * 1000;
        lat[n++] = l;
        if (ev.value == expected) expected++;
        else if (ev.value > expected) { missing += ev.value - expected; expected = ev.value + 1; }
        else dup++;
    }
    close(fd);
    qsort(lat, n, sizeof(double), cmp);
    double sum = 0; for (int i = 0; i < n; i++) sum += lat[i];
    double avg = n ? sum / n : 0, p50 = n ? lat[n/2] : 0, p95 = n ? lat[(int)(n*0.95)] : 0, p99 = n ? lat[(int)(n*0.99)] : 0, mx = n ? lat[n-1] : 0;
    printf("received=%d expected=%d missing=%d dup=%d avg=%.0f p50=%.0f p95=%.0f p99=%.0f max=%.0f\n", n, frames, missing, dup, avg, p50, p95, p99, mx);
    free(lat);
    return (n == frames && missing == 0 && dup == 0) ? 0 : 1;
}