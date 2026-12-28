/* SPDX-License-Identifier: MPL-2.0 */
/* P10 Stage 3c: broker liveness probe.
 *
 * Performs a single trivial control RPC (uhid_open + close) and exits 0.
 * If the broker is stalled (e.g. blocked writing async UHID events under the
 * global lock) this open never completes; the caller bounds it with timeout.
 */
#define _GNU_SOURCE
#include <fcntl.h>
#include <stdio.h>
#include <string.h>
#include <unistd.h>
#include <errno.h>

int main(void) {
    int fd = open("/dev/uhid", O_RDWR | O_NONBLOCK);
    if (fd < 0) { fprintf(stderr, "ping open: %s\n", strerror(errno)); return 1; }
    close(fd);
    printf("ping ok\n");
    return 0;
}