// SPDX-License-Identifier: MPL-2.0
// P16a hidraw reference checker (real kernel only): discovers a hidraw
// node by HID_UNIQ + vendor/product, dumps enumeration/sysfs relation,
// descriptor and raw-info ioctls, feature get/set, input read with
// poll/nonblocking, output write, multi-open/dup behaviour, and finally
// (after the creator is killed by the script via a marker file) the
// after-deletion behaviour on the still-open fd.
//
// Usage: hidraw_ref_check <uniq> <vendor:product:bus> <profile> <marker-file>
//   profile: ds5bt | ds4bt | switch   (selects output/feature payloads)
#define _GNU_SOURCE
#include <linux/hidraw.h>
#include <sys/ioctl.h>
#include <sys/stat.h>
#include <fcntl.h>
#include <unistd.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <errno.h>
#include <dirent.h>
#include <poll.h>
#include <time.h>
#include <limits.h>

static long long mono_ms(void) {
    struct timespec ts;
    clock_gettime(CLOCK_MONOTONIC, &ts);
    return (long long)ts.tv_sec * 1000 + ts.tv_nsec / 1000000;
}

static int read_file(const char *path, char *buf, size_t cap) {
    int fd = open(path, O_RDONLY);
    if (fd < 0) return -1;
    ssize_t n = read(fd, buf, cap - 1);
    close(fd);
    if (n < 0) return -1;
    buf[n] = '\0';
    return (int)n;
}

static void print_hex(const char *label, const unsigned char *p, int n) {
    printf("%s len=%d hexprefix=", label, n);
    int m = n < 48 ? n : 48;
    for (int i = 0; i < m; i++) printf("%02x", p[i]);
    printf("\n");
    fflush(stdout);
}

static unsigned long long fnv1a(const unsigned char *p, int n) {
    unsigned long long h = 1469598103934665603ULL;
    for (int i = 0; i < n; i++) { h ^= p[i]; h *= 1099511628211ULL; }
    return h;
}

/* Find hidraw node whose uevent HID_UNIQ matches and RAWINFO matches. */
static int discover(const char *uniq, unsigned want_vid, unsigned want_pid, unsigned want_bus,
                    char *nodebuf, size_t cap, char *linkbuf, size_t lcap) {
    for (int attempt = 0; attempt < 50; attempt++) {
        DIR *d = opendir("/sys/class/hidraw");
        if (!d) { usleep(200 * 1000); continue; }
        struct dirent *e;
        int found = -1;
        while ((e = readdir(d)) != NULL) {
            if (strncmp(e->d_name, "hidraw", 6) != 0) continue;
            char path[PATH_MAX], content[4096];
            snprintf(path, sizeof(path), "/sys/class/hidraw/%s/device/uevent", e->d_name);
            if (read_file(path, content, sizeof(content)) < 0) continue;
            char needle[128];
            snprintf(needle, sizeof(needle), "HID_UNIQ=%s", uniq);
            if (!strstr(content, needle)) continue;
            snprintf(nodebuf, cap, "/dev/%s", e->d_name);
            int fd = open(nodebuf, O_RDWR | O_NONBLOCK | O_CLOEXEC);
            if (fd < 0) fd = open(nodebuf, O_RDONLY | O_NONBLOCK | O_CLOEXEC);
            if (fd < 0) continue;
            struct hidraw_devinfo info;
            memset(&info, 0, sizeof(info));
            int ok = ioctl(fd, HIDIOCGRAWINFO, &info) == 0 &&
                     info.vendor == (short)want_vid && info.product == (short)want_pid && info.bustype == want_bus;
            close(fd);
            if (!ok) continue;
            snprintf(path, sizeof(path), "/sys/class/hidraw/%s", e->d_name);
            ssize_t ln = readlink(path, linkbuf, lcap - 1);
            if (ln >= 0) linkbuf[ln] = '\0'; else linkbuf[0] = '\0';
            found = 1;
            break;
        }
        closedir(d);
        if (found == 1) return 0;
        usleep(200 * 1000);
    }
    return -1;
}

static void dump_sysfs(const char *node, const char *link) {
    char path[PATH_MAX], content[8192];
    printf("HIDRAW sysfs-link %s -> %s\n", node, link[0] ? link : "?");
    /* hid device dir = <node sysfs>/device ; input siblings under ../input* */
    const char *base = strrchr(link, '/');
    (void)base;
    /* resolve device dir path via /sys/class/hidraw/<name>/device */
    char devdir[PATH_MAX];
    const char *name = strrchr(node, '/');
    snprintf(devdir, sizeof(devdir), "/sys/class/hidraw/%s/device", name ? name + 1 : "?");
    snprintf(path, sizeof(path), "%s/uevent", devdir);
    if (read_file(path, content, sizeof(content)) > 0) {
        printf("HIDRAW hid-uevent:\n%s", content);
        if (content[0] && content[strlen(content) - 1] != '\n') printf("\n");
    } else {
        printf("HIDRAW hid-uevent unreadable errno=%d\n", errno);
    }
    DIR *d = opendir(devdir);
    if (d) {
        struct dirent *e;
        printf("HIDRAW hid-device-entries:");
        while ((e = readdir(d)) != NULL) {
            if (e->d_name[0] == '.') continue;
            printf(" %s", e->d_name);
        }
        printf("\n");
        closedir(d);
    }
    /* input children: <devdir>/input/inputN/eventM uevent summary */
    DIR *di = opendir(devdir);
    if (di) {
        struct dirent *e;
        while ((e = readdir(di)) != NULL) {
            if (strncmp(e->d_name, "input", 5) != 0) continue;
            char ipath[PATH_MAX];
            snprintf(ipath, sizeof(ipath), "%s/%s", devdir, e->d_name);
            DIR *dc = opendir(ipath);
            if (dc) {
                struct dirent *c;
                printf("HIDRAW input-child %s entries:", e->d_name);
                while ((c = readdir(dc)) != NULL) {
                    if (c->d_name[0] == '.') continue;
                    printf(" %s", c->d_name);
                }
                printf("\n");
                closedir(dc);
            }
            char upath[PATH_MAX];
            snprintf(upath, sizeof(upath), "%s/uevent", ipath);
            if (read_file(upath, content, sizeof(content)) > 0) {
                /* first lines: PRODUCT/NAME/PHYS/UNIQ/PROP */
                printf("HIDRAW input-uevent %s:\n", e->d_name);
                char *save = NULL;
                for (char *line = strtok_r(content, "\n", &save); line; line = strtok_r(NULL, "\n", &save)) {
                    if (strncmp(line, "EV=", 3) == 0 || strncmp(line, "KEY=", 4) == 0 ||
                        strncmp(line, "ABS=", 4) == 0 || strncmp(line, "FF=", 3) == 0)
                        continue;
                    printf("  %s\n", line);
                }
            }
        }
        closedir(di);
    }
    fflush(stdout);
}

static int read_burst(int fd, int ms, const char *label, int *first_id_out, int *first_len_out) {
    unsigned char buf[8192];
    int total = 0, reports = 0;
    long long end = mono_ms() + ms;
    if (first_id_out) *first_id_out = -1;
    if (first_len_out) *first_len_out = 0;
    while (mono_ms() < end) {
        struct pollfd pfd = {.fd = fd, .events = POLLIN};
        int pr = poll(&pfd, 1, 100);
        if (pr <= 0) continue;
        ssize_t n = read(fd, buf, sizeof(buf));
        if (n <= 0) break;
        if (reports == 0) {
            print_hex("HIDRAW first-report", buf, (int)n < 64 ? (int)n : 64);
            printf("HIDRAW first-report-len=%zd id=%d\n", n, buf[0]);
            if (first_id_out) *first_id_out = buf[0];
            if (first_len_out) *first_len_out = (int)n;
        }
        reports++;
        total += (int)n;
    }
    printf("HIDRAW read %s reports=%d bytes=%d\n", label, reports, total);
    fflush(stdout);
    return reports;
}

int main(int argc, char **argv) {
    if (argc < 5) {
        fprintf(stderr, "usage: hidraw_ref_check <uniq> <vid:pid:bus> <profile> <marker-file>\n");
        return 1;
    }
    const char *uniq = argv[1];
    unsigned vid = 0, pid = 0, bus = 0;
    if (sscanf(argv[2], "%x:%x:%x", &vid, &pid, &bus) != 3) {
        fprintf(stderr, "bad vid:pid:bus %s\n", argv[2]);
        return 1;
    }
    const char *profile = argv[3];
    const char *marker = argv[4];
    char node[128], linkbuf[PATH_MAX];
    const char *forced = getenv("HIDRAW_NODE");
    if (forced && *forced) {
        snprintf(node, sizeof(node), "%s", forced);
        linkbuf[0] = '\0';
    } else if (discover(uniq, vid, pid, bus, node, sizeof(node), linkbuf, sizeof(linkbuf)) < 0) {
        printf("HIDRAW discover-failed uniq=%s vid=0x%x pid=0x%x bus=%u\n", uniq, vid, pid, bus);
        return 2;
    }
    printf("HIDRAW node=%s uniq=%s\n", node, uniq);
    dump_sysfs(node, linkbuf);
    int fd = open(node, O_RDWR | O_NONBLOCK | O_CLOEXEC);
    int opened_rdwr = fd >= 0;
    if (fd < 0) fd = open(node, O_RDONLY | O_NONBLOCK | O_CLOEXEC);
    if (fd < 0) { printf("HIDRAW open-failed errno=%d\n", errno); return 2; }
    printf("HIDRAW open rdwr=%d\n", opened_rdwr);

    int descsz = -1;
    errno = 0;
    int rc = ioctl(fd, HIDIOCGRDESCSIZE, &descsz);
    printf("HIDRAW rdescsize rc=%d errno=%d size=%d\n", rc, errno, descsz);
    if (rc == 0 && descsz > 0 && descsz < 65536) {
        char *rbuf = malloc(sizeof(unsigned int) + descsz + 64);
        struct hidraw_report_descriptor *rd = (struct hidraw_report_descriptor *)rbuf;
        rd->size = descsz;
        errno = 0;
        int rc2 = ioctl(fd, HIDIOCGRDESC, rd);
        printf("HIDRAW rdesc rc=%d errno=%d returned_size=%u fnv1a=0x%016llx\n",
               rc2, errno, rd->size, fnv1a(rd->value, (int)rd->size));
        print_hex("HIDRAW rdesc-prefix", rd->value, (int)rd->size);
        free(rbuf);
    }
    struct hidraw_devinfo info;
    memset(&info, 0, sizeof(info));
    errno = 0;
    rc = ioctl(fd, HIDIOCGRAWINFO, &info);
    printf("HIDRAW rawinfo rc=%d errno=%d bustype=%u vendor=0x%04x product=0x%04x\n",
           rc, errno, info.bustype, info.vendor & 0xffff, info.product & 0xffff);
    char sval[256];
    errno = 0; rc = ioctl(fd, HIDIOCGRAWNAME(sizeof(sval)), sval);
    printf("HIDRAW rawname rc=%d errno=%d value=[%s]\n", rc, errno, rc > 0 ? sval : "");
    errno = 0; rc = ioctl(fd, HIDIOCGRAWPHYS(sizeof(sval)), sval);
    printf("HIDRAW rawphys rc=%d errno=%d value=[%s]\n", rc, errno, rc > 0 ? sval : "");
    errno = 0; rc = ioctl(fd, HIDIOCGRAWUNIQ(sizeof(sval)), sval);
    printf("HIDRAW rawuniq rc=%d errno=%d value=[%s]\n", rc, errno, rc > 0 ? sval : "");

    /* Feature reports: try profile-appropriate report ids. */
    const unsigned char fids_ds5[] = {0x05, 0x02, 0x01};
    const unsigned char fids_ds4[] = {0x03, 0x05, 0x04};
    const unsigned char fids_sw[] = {0x01, 0x10, 0x02};
    const unsigned char *fids = strcmp(profile, "switch") == 0 ? fids_sw
                              : strcmp(profile, "ds4bt") == 0 ? fids_ds4 : fids_ds5;
    for (int i = 0; i < 3; i++) {
        unsigned char buf[64];
        memset(buf, 0, sizeof(buf));
        buf[0] = fids[i];
        errno = 0;
        int frc = ioctl(fd, HIDIOCGFEATURE(sizeof(buf)), buf);
        int nz = 0;
        for (int k = 1; k < 64; k++) if (buf[k]) nz++;
        printf("HIDRAW feature-get id=0x%02x rc=%d errno=%d nonzero_bytes=%d\n", fids[i], frc, errno, nz);
        print_hex("HIDRAW feature-get-data", buf, 16);
        memset(buf, 0, sizeof(buf));
        buf[0] = fids[i];
        errno = 0;
        int frc2 = ioctl(fd, HIDIOCSFEATURE(sizeof(buf)), buf);
        printf("HIDRAW feature-set id=0x%02x rc=%d errno=%d\n", fids[i], frc2, errno);
        fflush(stdout);
    }

    /* Blocking semantics probe: clear O_NONBLOCK and poll with timeout
     * via poll() first (should be readable while streaming), then a
     * short read. Then restore nonblocking and check EAGAIN behaviour
     * after draining. */
    int fl = fcntl(fd, F_GETFL);
    fcntl(fd, F_SETFL, fl & ~O_NONBLOCK);
    struct pollfd pfd = {.fd = fd, .events = POLLIN};
    int pr = poll(&pfd, 1, 2000);
    printf("HIDRAW poll-blocking pollrc=%d revents=0x%x\n", pr, pfd.revents);
    unsigned char rbuf2[8192];
    errno = 0;
    ssize_t nread = (pr > 0) ? read(fd, rbuf2, sizeof(rbuf2)) : -2;
    printf("HIDRAW read-blocking-after-poll n=%zd errno=%d\n", nread, errno);
    fcntl(fd, F_SETFL, fl | O_NONBLOCK);
    read_burst(fd, 2500, "main", NULL, NULL);
    /* Drain to EAGAIN to prove nonblocking error. */
    int eagain_errno = 0;
    for (int i = 0; i < 100; i++) {
        ssize_t n = read(fd, rbuf2, sizeof(rbuf2));
        if (n < 0) { eagain_errno = errno; break; }
        if (n == 0) { eagain_errno = 0; break; }
    }
    printf("HIDRAW read-nonblocking-eagain errno=%d\n", eagain_errno);

    /* Output write (profile-specific payload). */
    {
        unsigned char out[80];
        memset(out, 0, sizeof(out));
        int outlen = 0;
        if (strcmp(profile, "switch") == 0) { out[0] = 0x01; outlen = 64; }
        else if (strcmp(profile, "ds4bt") == 0) { out[0] = 0x11; outlen = 32; }
        else { out[0] = 0x31; outlen = 78; }
        errno = 0;
        ssize_t wn = write(fd, out, outlen);
        printf("HIDRAW write-output id=0x%02x len=%d written=%zd errno=%d\n", out[0], outlen, wn, errno);
        fflush(stdout);
    }

    /* Edge-length protocol probes (P16c): print rc/errno per case. */
    {
        unsigned char small[2] = {0x01, 0x00};
        errno = 0; ssize_t w0 = write(fd, small, 0);
        printf("EDGE write0 rc=%zd errno=%d\n", w0, errno);
        errno = 0; ssize_t w1 = write(fd, small, 1);
        printf("EDGE write1 rc=%zd errno=%d\n", w1, errno);
        unsigned char *big = malloc(4200);
        memset(big, 0, 4200);
        big[0] = 0x01;
        errno = 0; ssize_t w4096 = write(fd, big, 4096);
        printf("EDGE write4096 rc=%zd errno=%d\n", w4096, errno);
        errno = 0; ssize_t w4097 = write(fd, big, 4097);
        printf("EDGE write4097 rc=%zd errno=%d\n", w4097, errno);
        unsigned char one[1] = {0x05};
        errno = 0; int g1 = ioctl(fd, HIDIOCGFEATURE(1), one);
        printf("EDGE getfeat_len1 rc=%d errno=%d\n", g1, errno);
        errno = 0; int g0 = ioctl(fd, HIDIOCGFEATURE(0), one);
        printf("EDGE getfeat_len0 rc=%d errno=%d\n", g0, errno);
        errno = 0; int s1 = ioctl(fd, HIDIOCSFEATURE(1), one);
        printf("EDGE setfeat_len1 rc=%d errno=%d\n", s1, errno);
        big[0] = 0x05;
        errno = 0; int s4097 = ioctl(fd, HIDIOCSFEATURE(4097), big);
        printf("EDGE setfeat_4097 rc=%d errno=%d\n", s4097, errno);
        unsigned char iobuf[64];
        memset(iobuf, 0, sizeof(iobuf));
        iobuf[0] = 0x02;
        for (int i = 1; i < 16; i++) iobuf[i] = (unsigned char)i;
        errno = 0; int si = ioctl(fd, HIDIOCSINPUT(16), iobuf);
        printf("EDGE setinput rc=%d errno=%d\n", si, errno);
        memset(iobuf, 0, sizeof(iobuf));
        iobuf[0] = 0x02;
        errno = 0; int gi = ioctl(fd, HIDIOCGINPUT(64), iobuf);
        printf("EDGE getinput rc=%d errno=%d first=%d\n", gi, errno, gi > 0 ? iobuf[0] : -1);
        memset(iobuf, 0, sizeof(iobuf));
        iobuf[0] = 0x03;
        errno = 0; int go = ioctl(fd, HIDIOCGOUTPUT(64), iobuf);
        printf("EDGE getoutput rc=%d errno=%d first=%d\n", go, errno, go > 0 ? iobuf[0] : -1);
        memset(iobuf, 0, sizeof(iobuf));
        iobuf[0] = 0x03;
        for (int i = 1; i < 16; i++) iobuf[i] = (unsigned char)(0xa0 + i);
        errno = 0; int so = ioctl(fd, HIDIOCSOUTPUT(16), iobuf);
        printf("EDGE setoutput rc=%d errno=%d\n", so, errno);
        free(big);
        fflush(stdout);
    }

    /* Multi-open and dup. */
    int fd2 = open(node, O_RDONLY | O_NONBLOCK | O_CLOEXEC);
    printf("HIDRAW second-open fd2_rc=%d errno=%d\n", fd2 >= 0 ? 0 : -1, fd2 >= 0 ? 0 : errno);
    if (fd2 >= 0) {
        read_burst(fd2, 1200, "second-open", NULL, NULL);
        close(fd2);
    }
    int fdd = dup(fd);
    printf("HIDRAW dup rc=%d\n", fdd >= 0 ? 0 : -1);
    if (fdd >= 0) {
        int a = read_burst(fd, 700, "dup-shared-a", NULL, NULL);
        int b = read_burst(fdd, 700, "dup-shared-b", NULL, NULL);
        printf("HIDRAW dup-shared total_a=%d total_b=%d\n", a, b);
        close(fdd);
    }
    fflush(stdout);

    /* Signal the script to kill the creator, then observe deletion. */
    int mf = open(marker, O_WRONLY | O_CREAT | O_TRUNC, 0644);
    if (mf >= 0) close(mf);
    int gone = 0;
    for (int i = 0; i < 100; i++) {
        if (access(node, F_OK) < 0) { gone = 1; break; }
        usleep(100 * 1000);
    }
    printf("HIDRAW device-node-gone=%d\n", gone);
    {
        unsigned char buf[256];
        errno = 0;
        ssize_t n = read(fd, buf, sizeof(buf));
        printf("HIDRAW after-delete read n=%zd errno=%d\n", n, errno);
        int sz = -1;
        errno = 0;
        int rc3 = ioctl(fd, HIDIOCGRDESCSIZE, &sz);
        printf("HIDRAW after-delete rdescsize rc=%d errno=%d size=%d\n", rc3, errno, sz);
        char nm[256] = "";
        errno = 0;
        int rc4 = ioctl(fd, HIDIOCGRAWNAME(sizeof(nm)), nm);
        printf("HIDRAW after-delete rawname rc=%d errno=%d\n", rc4, errno);
        struct pollfd p2 = {.fd = fd, .events = POLLIN};
        int pr2 = poll(&p2, 1, 200);
        printf("HIDRAW after-delete poll rc=%d revents=0x%x\n", pr2, p2.revents);
    }
    close(fd);
    return 0;
}
