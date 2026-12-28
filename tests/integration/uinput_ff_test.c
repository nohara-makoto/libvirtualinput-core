/* SPDX-License-Identifier: MPL-2.0 */
/* P3b: standard uinput FF upload/erase handshake and EV_FF playback via uinput read. */
#define _GNU_SOURCE
#include <errno.h>
#include <fcntl.h>
#include <linux/input.h>
#include <linux/uinput.h>
#include <poll.h>
#include <pthread.h>
#include <stdatomic.h>
#include <stdint.h>
#include <stdio.h>
#include <string.h>
#include <sys/ioctl.h>
#include <sys/socket.h>
#include <time.h>
#include <unistd.h>

static int failures;
#define CHECK(c) do { if (!(c)) { fprintf(stderr, "FAIL %d: %s (errno=%s)\n", __LINE__, #c, strerror(errno)); failures++; } } while (0)

static atomic_int g_running = 1;
static atomic_int g_thread_failures = 0;
static pthread_mutex_t g_lock = PTHREAD_MUTEX_INITIALIZER;
static pthread_cond_t g_cv = PTHREAD_COND_INITIALIZER;
static int g_upload_done = 0;
static struct uinput_ff_upload g_up;
static int g_erase_done = 0;
static struct uinput_ff_erase g_er;
static int g_play_count = 0;
static int g_last_play_code = -1;
static int g_last_play_value = -1;

static int wait_flag(pthread_cond_t *cv, int *flag) {
    struct timespec ts;
    clock_gettime(CLOCK_REALTIME, &ts);
    ts.tv_sec += 5;
    pthread_mutex_lock(&g_lock);
    while (!*flag) {
        if (pthread_cond_timedwait(cv, &g_lock, &ts) != 0) {
            int e = errno;
            pthread_mutex_unlock(&g_lock);
            errno = e ? e : ETIMEDOUT;
            return -1;
        }
    }
    pthread_mutex_unlock(&g_lock);
    return 0;
}

static void *producer_loop(void *arg) {
    int ufd = (int)(intptr_t)arg;
    while (atomic_load(&g_running)) {
        struct pollfd p = { .fd = ufd, .events = POLLIN };
        int rc = poll(&p, 1, 100);
        if (rc < 0) {
            if (errno == EINTR) continue;
            break;
        }
        if (rc == 0) continue;
        struct input_event ev;
        ssize_t n = read(ufd, &ev, sizeof(ev));
        if (n != (ssize_t)sizeof(ev)) {
            if (!atomic_load(&g_running)) break;
            if (n < 0 && (errno == EAGAIN || errno == EWOULDBLOCK || errno == EINTR)) continue;
            atomic_fetch_add(&g_thread_failures, 1);
            break;
        }
        if (ev.type == EV_UINPUT && ev.code == UI_FF_UPLOAD) {
            struct uinput_ff_upload up;
            memset(&up, 0, sizeof(up));
            up.request_id = (uint32_t)ev.value;
            if (ioctl(ufd, UI_BEGIN_FF_UPLOAD, &up) < 0) {
                atomic_fetch_add(&g_thread_failures, 1);
                continue;
            }
            if (up.effect.type != FF_RUMBLE || up.effect.id < 0 || up.effect.id >= 16 ||
                up.effect.u.rumble.strong_magnitude != 24576 ||
                up.effect.u.rumble.weak_magnitude != 4096 ||
                up.effect.replay.length != 150) {
                atomic_fetch_add(&g_thread_failures, 1);
                continue;
            }
            up.retval = 0;
            if (ioctl(ufd, UI_END_FF_UPLOAD, &up) < 0) {
                atomic_fetch_add(&g_thread_failures, 1);
                continue;
            }
            pthread_mutex_lock(&g_lock);
            g_up = up;
            g_upload_done = 1;
            pthread_cond_broadcast(&g_cv);
            pthread_mutex_unlock(&g_lock);
        } else if (ev.type == EV_UINPUT && ev.code == UI_FF_ERASE) {
            struct uinput_ff_erase er;
            memset(&er, 0, sizeof(er));
            er.request_id = (uint32_t)ev.value;
            if (ioctl(ufd, UI_BEGIN_FF_ERASE, &er) < 0) {
                atomic_fetch_add(&g_thread_failures, 1);
                continue;
            }
            er.retval = 0;
            if (ioctl(ufd, UI_END_FF_ERASE, &er) < 0) {
                atomic_fetch_add(&g_thread_failures, 1);
                continue;
            }
            pthread_mutex_lock(&g_lock);
            g_er = er;
            g_erase_done = 1;
            pthread_cond_broadcast(&g_cv);
            pthread_mutex_unlock(&g_lock);
        } else if (ev.type == EV_FF) {
            pthread_mutex_lock(&g_lock);
            g_play_count++;
            g_last_play_code = (int)ev.code;
            g_last_play_value = (int)ev.value;
            pthread_cond_broadcast(&g_cv);
            pthread_mutex_unlock(&g_lock);
        }
    }
    return NULL;
}

int main(int argc, char **argv) {
    int ufd = open("/dev/uinput", O_RDWR | O_NONBLOCK);
    CHECK(ufd >= 0);
    if (ufd < 0) return 1;
    CHECK(ioctl(ufd, UI_SET_EVBIT, EV_KEY) == 0);
    CHECK(ioctl(ufd, UI_SET_FFBIT, FF_RUMBLE) == 0);
    CHECK(ioctl(ufd, UI_SET_KEYBIT, BTN_SOUTH) == 0);
    struct uinput_setup setup;
    memset(&setup, 0, sizeof(setup));
    setup.id.bustype = BUS_USB;
    setup.id.vendor = 0x045e;
    setup.id.product = 0x028e;
    setup.id.version = 0x0114;
    setup.ff_effects_max = 16;
    snprintf(setup.name, sizeof(setup.name), "Virtual uinput FF pad");
    CHECK(ioctl(ufd, UI_DEV_SETUP, &setup) == 0);
    CHECK(ioctl(ufd, UI_DEV_CREATE) == 0);

    pthread_t th;
    CHECK(pthread_create(&th, NULL, producer_loop, (void *)(intptr_t)ufd) == 0);

    char node[64];
    if (argc > 1) {
        snprintf(node, sizeof(node), "%s", argv[1]);
    } else {
        snprintf(node, sizeof(node), "/dev/input/event%u", 1000 + 2 * (0));
        FILE *p = popen("vinputctl list --json", "r");
        if (p) {
            char jbuf[16384];
            size_t n = fread(jbuf, 1, sizeof(jbuf) - 1, p);
            jbuf[n] = '\0';
            pclose(p);
            char *last_ev = strstr(jbuf, "\"event_node\":");
            if (last_ev) {
                last_ev += 13;
                while (*last_ev == ' ' || *last_ev == '\n' || *last_ev == '\t') last_ev++;
                if (*last_ev == '"') last_ev++;
                char *endq = strchr(last_ev, '"');
                if (endq && (size_t)(endq - last_ev) < sizeof(node)) {
                    memcpy(node, last_ev, (size_t)(endq - last_ev));
                    node[endq - last_ev] = '\0';
                }
            }
        }
    }
    int fd = open(node, O_RDWR);
    CHECK(fd >= 0);
    if (fd < 0) {
        atomic_store(&g_running, 0);
        shutdown(ufd, SHUT_RDWR);
        pthread_join(th, NULL);
        return 1;
    }

    struct ff_effect fx;
    memset(&fx, 0, sizeof(fx));
    fx.id = -1;
    fx.type = FF_RUMBLE;
    fx.u.rumble.strong_magnitude = 24576;
    fx.u.rumble.weak_magnitude = 4096;
    fx.replay.length = 150;
    CHECK(ioctl(fd, EVIOCSFF, &fx) == 0);
    CHECK(fx.id >= 0);

    CHECK(wait_flag(&g_cv, &g_upload_done) == 0);
    pthread_mutex_lock(&g_lock);
    struct uinput_ff_upload up = g_up;
    pthread_mutex_unlock(&g_lock);
    CHECK(up.request_id >= 1);
    CHECK(up.effect.id == fx.id);
    CHECK(up.effect.u.rumble.strong_magnitude == 24576);
    CHECK(up.effect.u.rumble.weak_magnitude == 4096);
    CHECK(up.effect.replay.length == 150);

    struct input_event play;
    memset(&play, 0, sizeof(play));
    play.type = EV_FF;
    play.code = (uint16_t)fx.id;
    play.value = 1;
    CHECK(write(fd, &play, sizeof(play)) == (ssize_t)sizeof(play));

    struct timespec ts;
    clock_gettime(CLOCK_REALTIME, &ts);
    ts.tv_sec += 5;
    pthread_mutex_lock(&g_lock);
    while (g_play_count < 1) {
        if (pthread_cond_timedwait(&g_cv, &g_lock, &ts) != 0) break;
    }
    int pc = g_play_count;
    int lc = g_last_play_code;
    int lv = g_last_play_value;
    pthread_mutex_unlock(&g_lock);
    CHECK(pc >= 1 && lc == (int)fx.id && lv == 1);

    play.value = 0;
    CHECK(write(fd, &play, sizeof(play)) == (ssize_t)sizeof(play));

    CHECK(ioctl(fd, EVIOCRMFF, fx.id) == 0);

    CHECK(wait_flag(&g_cv, &g_erase_done) == 0);
    pthread_mutex_lock(&g_lock);
    struct uinput_ff_erase er = g_er;
    pthread_mutex_unlock(&g_lock);
    CHECK(er.request_id >= 1);
    CHECK(er.effect_id == (uint32_t)fx.id);
    CHECK(er.retval == 0);

    close(fd);
    ioctl(ufd, UI_DEV_DESTROY);
    atomic_store(&g_running, 0);
    shutdown(ufd, SHUT_RDWR);
    pthread_join(th, NULL);
    close(ufd);
    CHECK(atomic_load(&g_thread_failures) == 0);
    if (failures) return 1;
    printf("uinput ff ok\n");
    return 0;
}