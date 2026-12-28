/* SPDX-License-Identifier: MPL-2.0 */
/* P10 Stage 3c: open N UHID sessions and optionally hold them.
 *
 * Used to verify that a SIGKILLed producer's sessions are reclaimed by the
 * broker (connection drop -> reclaim_conn), freeing the global session slots.
 */
#define _GNU_SOURCE
#include <fcntl.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>
#include <errno.h>

int main(int argc, char **argv) {
    int n = (argc > 1) ? atoi(argv[1]) : 64;
    int hold = (argc > 2 && strcmp(argv[2], "hold") == 0);
    if (n < 1 || n > 128) n = 64;
    static int fds[128];
    for (int i = 0; i < n; i++) {
        fds[i] = open("/dev/uhid", O_RDWR | O_NONBLOCK);
        if (fds[i] < 0) {
            fprintf(stderr, "open %d failed: %s\n", i, strerror(errno));
            return 1;
        }
    }
    printf("opened %d\n", n);
    fflush(stdout);
    if (hold) pause();
    return 0;
}