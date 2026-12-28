/* SPDX-License-Identifier: MPL-2.0 */
/* Preloaded before libvinput-preload.so: its constructor runs first and
 * performs ordinary I/O, exercising the interposer's bootstrap path. */
#define _GNU_SOURCE
#include <fcntl.h>
#include <unistd.h>

__attribute__((constructor)) static void early_constructor(void) {
    int fd = open("/proc/self/status", O_RDONLY);
    if (fd < 0) return;
    char buf[64];
    (void)read(fd, buf, sizeof(buf));
    (void)close(fd);
}