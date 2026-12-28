/* SPDX-License-Identifier: MPL-2.0 */
/* P2: T20 1000 create/open/close/destroy lifecycle. */
#define _GNU_SOURCE
#include "virtualinput.h"

#include <dirent.h>
#include <errno.h>
#include <fcntl.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

static int fd_count(void) {
    DIR *d = opendir("/proc/self/fd");
    if (!d) return -1;
    int n = 0;
    struct dirent *e;
    while ((e = readdir(d)) != NULL)
        if (e->d_name[0] != '.') n++;
    closedir(d);
    return n;
}

static long rss_kb(void) {
    FILE *f = fopen("/proc/self/status", "r");
    if (!f) return -1;
    char line[256];
    long kb = -1;
    while (fgets(line, sizeof(line), f)) {
        if (strncmp(line, "VmRSS:", 6) == 0) {
            kb = strtol(line + 6, NULL, 10);
            break;
        }
    }
    fclose(f);
    return kb;
}

int main(void) {
    vi_options opt;
    memset(&opt, 0, sizeof(opt));
    opt.struct_size = sizeof(opt);
    opt.abi_version = 1;
    vi_context *ctx = NULL;
    if (vi_connect(&opt, &ctx) < 0) return 1;

    int base_fds = fd_count();
    long base_rss = rss_kb();
    for (int i = 0; i < 1000; i++) {
        vi_device_id pad = 0;
        if (vi_create_profile(ctx, "xbox360-compatible-v1", &pad) < 0) {
            fprintf(stderr, "create failed at %d\n", i);
            return 1;
        }
        char node[64];
        snprintf(node, sizeof(node), "/dev/input/event%u", 1000 + 2 * (pad - 1));
        int fd = open(node, O_RDONLY | O_NONBLOCK);
        if (fd < 0) {
            fprintf(stderr, "open %s failed at %d: %s\n", node, i, strerror(errno));
            return 1;
        }
        close(fd);
        if (vi_destroy(ctx, pad) < 0) {
            fprintf(stderr, "destroy failed at %d\n", i);
            return 1;
        }
    }
    int end_fds = fd_count();
    long end_rss = rss_kb();
    vi_disconnect(ctx);
    printf("fds %d -> %d, rss %ld -> %ld kB\n", base_fds, end_fds, base_rss, end_rss);
    if (end_fds > base_fds + 5) {
        fprintf(stderr, "fd leak\n");
        return 1;
    }
    if (base_rss > 0 && end_rss > base_rss + 4096) {
        fprintf(stderr, "rss growth\n");
        return 1;
    }
    printf("lifecycle ok\n");
    return 0;
}