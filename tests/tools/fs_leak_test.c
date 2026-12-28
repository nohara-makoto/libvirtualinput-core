/* SPDX-License-Identifier: MPL-2.0 */
/* P9: LSan leak probe for non-virtual scandir/opendir paths.
 *
 * Runs scandir/opendir on ordinary (non-virtual) absolute paths while the
 * preload is active in virtual mode.  A missing free() of the normalized path
 * copy in scandir() is detected by LSan (detect_leaks=1).
 */
#define _GNU_SOURCE
#include <dirent.h>
#include <stdio.h>
#include <stdlib.h>

static int scan(const char *p) {
    struct dirent **nl = NULL;
    int n = scandir(p, &nl, NULL, NULL);
    if (n >= 0) {
        for (int i = 0; i < n; i++) free(nl[i]);
        free(nl);
    }
    return n;
}

int main(void) {
    int a = scan("/tmp");
    int b = scan("/etc");
    int c = scan("/usr");
    DIR *d = opendir("/tmp");
    if (d) closedir(d);
    printf("scandir /tmp=%d /etc=%d /usr=%d opendir=%s\n", a, b, c, d ? "ok" : "fail");
    printf("leak probe ok\n");
    return 0;
}