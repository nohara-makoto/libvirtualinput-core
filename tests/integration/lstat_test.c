#define _GNU_SOURCE
/* SPDX-License-Identifier: MPL-2.0 */
#include <fcntl.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <unistd.h>
int main(void) {
    char p[] = "/tmp/vi-lstat-XXXXXX";
    int fd = mkstemp(p); if (fd < 0) return 1; close(fd);
    char link[256]; snprintf(link, sizeof(link), "%s.l", p);
    if (symlink(p, link) != 0) return 1;
    struct stat st;
    if (lstat(link, &st) != 0 || !S_ISLNK(st.st_mode)) return 1;
    if (stat(link, &st) != 0 || !S_ISREG(st.st_mode)) return 1;
    unlink(link); unlink(p);
    printf("lstat ok\n"); return 0;
}
