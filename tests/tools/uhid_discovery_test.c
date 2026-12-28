/* SPDX-License-Identifier: MPL-2.0 */
/* P10 Stage 3c: virtual UHID discovery probe (environment-agnostic).
 *
 * Prints a machine-readable line describing access/stat/open on /dev/uhid and
 * the real device number.  The caller compares this across preload modes and
 * against a no-preload baseline, so the test is valid whether or not a real
 * /dev/uhid exists (e.g. GitHub Actions runners have one).
 */
#define _GNU_SOURCE
#include <fcntl.h>
#include <stdio.h>
#include <string.h>
#include <unistd.h>
#include <errno.h>
#include <sys/stat.h>
#include <sys/sysmacros.h>

int main(void) {
    struct stat st;
    int a = access("/dev/uhid", R_OK | W_OK);
    int s = stat("/dev/uhid", &st);
    int is_chr = (s == 0) && S_ISCHR(st.st_mode);
    int rmaj = -1, rmin = -1;
    if (s == 0) { rmaj = major(st.st_rdev); rmin = minor(st.st_rdev); }
    int fd = open("/dev/uhid", O_RDWR | O_NONBLOCK);
    int o = fd >= 0;
    if (fd >= 0) close(fd);
    printf("access=%d stat=%d is_chr=%d open=%d rdevmaj=%d rdevmin=%d\n",
           a, s, is_chr, o, rmaj, rmin);
    return 0;
}