/* SPDX-License-Identifier: MPL-2.0 */
/* P9: filesystem-transparency probe for virtual input devices.
 *
 * Exercises stat/lstat/fstatat/statx/access/faccessat/open/fstat and
 * opendir/readdir on /dev/input and the given device paths, printing
 * success, errno, file type, major/minor and mtime.
 */
#define _GNU_SOURCE
#include <dirent.h>
#include <errno.h>
#include <fcntl.h>
#include <linux/stat.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <sys/sysmacros.h>
#include <sys/types.h>
#include <unistd.h>

static const char *typestr(mode_t m) {
    if (S_ISDIR(m)) return "dir";
    if (S_ISCHR(m)) return "chr";
    if (S_ISREG(m)) return "reg";
    return "other";
}

static void probe(const char *path) {
    struct stat st;
    int r;
    printf("== %s ==\n", path);

    errno = 0;
    r = stat(path, &st);
    printf("stat: r=%d errno=%d", r, r ? errno : 0);
    if (!r)
        printf(" type=%s rdev=%u:%u mtime=%ld", typestr(st.st_mode), major(st.st_rdev),
               minor(st.st_rdev), (long)st.st_mtime);
    printf("\n");

    errno = 0;
    r = lstat(path, &st);
    printf("lstat: r=%d errno=%d", r, r ? errno : 0);
    if (!r)
        printf(" type=%s rdev=%u:%u", typestr(st.st_mode), major(st.st_rdev),
               minor(st.st_rdev));
    printf("\n");

    errno = 0;
    r = fstatat(AT_FDCWD, path, &st, 0);
    printf("fstatat: r=%d errno=%d\n", r, r ? errno : 0);

    struct statx stx;
    errno = 0;
    r = statx(AT_FDCWD, path, 0, STATX_BASIC_STATS, &stx);
    printf("statx: r=%d errno=%d", r, r ? errno : 0);
    if (!r)
        printf(" type=%s rdev=%u:%u mtime=%ld", typestr(stx.stx_mode), stx.stx_rdev_major,
               stx.stx_rdev_minor, (long)stx.stx_mtime.tv_sec);
    printf("\n");

    errno = 0;
    r = access(path, F_OK);
    printf("access(F_OK): r=%d errno=%d\n", r, r ? errno : 0);
    errno = 0;
    r = faccessat(AT_FDCWD, path, F_OK, 0);
    printf("faccessat: r=%d errno=%d\n", r, r ? errno : 0);

    int fd = open(path, O_RDONLY | O_NONBLOCK);
    printf("open: fd=%d errno=%d\n", fd, fd < 0 ? errno : 0);
    if (fd >= 0) {
        struct stat fst;
        if (fstat(fd, &fst) == 0)
            printf("  fstat type=%s rdev=%u:%u\n", typestr(fst.st_mode),
                   major(fst.st_rdev), minor(fst.st_rdev));
        close(fd);
    }

    /* trailing slash on a non-directory must be ENOTDIR */
    char tpath[512];
    snprintf(tpath, sizeof(tpath), "%s/", path);
    errno = 0;
    r = stat(tpath, &st);
    printf("stat-trailing: r=%d errno=%d\n", r, r ? errno : 0);

    /* execute permission on a char node must be denied */
    errno = 0;
    r = access(path, X_OK);
    printf("access(X_OK): r=%d errno=%d\n", r, r ? errno : 0);
}

int main(int argc, char **argv) {
    probe("/dev/input");
    probe("/dev/input/");
    for (int i = 1; i < argc; i++) probe(argv[i]);

    DIR *d = opendir("/dev/input/");
    printf("opendir(/dev/input/): %s\n", d ? "OK" : "FAIL");
    if (d) {
        struct dirent *e;
        while ((e = readdir(d)) != NULL)
            printf("  entry %s type=%d\n", e->d_name, e->d_type);
        closedir(d);
    }

    /* non-virtual scandir must succeed without leaking the normalized copy */
    struct dirent **nl = NULL;
    int n = scandir("/tmp", &nl, NULL, NULL);
    printf("scandir(/tmp): n=%d\n", n);
    if (n >= 0) {
        for (int i = 0; i < n; i++) free(nl[i]);
        free(nl);
    }
    return 0;
}