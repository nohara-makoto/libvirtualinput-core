/* SPDX-License-Identifier: MPL-2.0 */
/* P9: SDL2 joystick / gamepad diagnostic list + optional --watch.
 *
 * Lists EVERY joystick (not just the first) and, separately, the devices that
 * SDL maps as GameControllers.  Watch mode prints UTC timestamps, SDL instance
 * IDs, device path/GUID/name, and add/remove/button/axis/hat/sensor events
 * with the matching device metadata.  Success is not tied to any device name.
 * Uses only the public SDL2 API.
 */
#define _GNU_SOURCE
#include <SDL.h>

#include <signal.h>
#include <stdbool.h>
#include <stdio.h>
#include <string.h>
#include <time.h>

static volatile sig_atomic_t g_stop = 0;
static void on_sig(int s) { (void)s; g_stop = 1; }

static const char *type_name(SDL_JoystickType t) {
    switch (t) {
    case SDL_JOYSTICK_TYPE_GAMECONTROLLER: return "gamecontroller";
    case SDL_JOYSTICK_TYPE_WHEEL: return "wheel";
    case SDL_JOYSTICK_TYPE_ARCADE_STICK: return "arcade-stick";
    case SDL_JOYSTICK_TYPE_FLIGHT_STICK: return "flight-stick";
    case SDL_JOYSTICK_TYPE_DANCE_PAD: return "dance-pad";
    case SDL_JOYSTICK_TYPE_GUITAR: return "guitar";
    case SDL_JOYSTICK_TYPE_DRUM_KIT: return "drum-kit";
    case SDL_JOYSTICK_TYPE_ARCADE_PAD: return "arcade-pad";
    case SDL_JOYSTICK_TYPE_THROTTLE: return "throttle";
    case SDL_JOYSTICK_TYPE_UNKNOWN: return "unknown";
    default: return "other";
    }
}

typedef struct {
    bool open;
    int idx;
    SDL_JoystickID inst;
    char path[512];
    char guid[64];
    char name[128];
} pad_info_t;

#define MAX_PADS 64
static pad_info_t g_info[MAX_PADS];
static SDL_GameController *g_pads[MAX_PADS];
/* Per-(device, sensor) throttle so accel and gyro each log ~10 Hz independently. */
static Uint32 g_last_sensor_ms[MAX_PADS][4];

static void ts_now(char *out, size_t n) {
    struct timespec ts;
    struct tm tm;
    clock_gettime(CLOCK_REALTIME, &ts);
    gmtime_r(&ts.tv_sec, &tm);
    snprintf(out, n, "%04d-%02d-%02dT%02d:%02d:%02d.%03dZ",
             tm.tm_year + 1900, tm.tm_mon + 1, tm.tm_mday,
             tm.tm_hour, tm.tm_min, tm.tm_sec, (int)(ts.tv_nsec / 1000000));
}

static void guid_str(SDL_JoystickGUID g, char *out, size_t n) {
    SDL_GUIDToString(g, out, (int)n);
}

static pad_info_t *find_info_by_inst(SDL_JoystickID inst) {
    for (int i = 0; i < MAX_PADS; ++i) {
        if (g_info[i].open && g_info[i].inst == inst) return &g_info[i];
    }
    return NULL;
}

static void sensor_names(SDL_GameController *g, char *out, size_t n) {
    out[0] = '\0';
    bool first = true;
    if (SDL_GameControllerHasSensor(g, SDL_SENSOR_ACCEL)) {
        snprintf(out + strlen(out), n - strlen(out), "%saccel", first ? "" : ",");
        first = false;
    }
    if (SDL_GameControllerHasSensor(g, SDL_SENSOR_GYRO)) {
        snprintf(out + strlen(out), n - strlen(out), "%sgyro", first ? "" : ",");
        first = false;
    }
    if (first) snprintf(out, n, "none");
}

static void enable_sensors(SDL_GameController *g) {
    if (SDL_GameControllerHasSensor(g, SDL_SENSOR_ACCEL))
        SDL_GameControllerSetSensorEnabled(g, SDL_SENSOR_ACCEL, SDL_TRUE);
    if (SDL_GameControllerHasSensor(g, SDL_SENSOR_GYRO))
        SDL_GameControllerSetSensorEnabled(g, SDL_SENSOR_GYRO, SDL_TRUE);
}

static void open_pad(int idx) {
    if (idx < 0 || idx >= MAX_PADS || g_info[idx].open) return;
    SDL_GameController *g = SDL_GameControllerOpen(idx);
    if (!g) {
        char ts[64];
        ts_now(ts, sizeof ts);
        printf("OPEN_FAIL ts=%s idx=%d error=%s\n", ts, idx, SDL_GetError());
        fflush(stdout);
        return;
    }

    memset(&g_info[idx], 0, sizeof g_info[idx]);
    g_info[idx].open = true;
    g_info[idx].idx = idx;
    g_info[idx].inst = SDL_JoystickInstanceID(SDL_GameControllerGetJoystick(g));
    const char *p = SDL_JoystickPathForIndex(idx);
    snprintf(g_info[idx].path, sizeof g_info[idx].path, "%s", p ? p : "(null)");
    guid_str(SDL_JoystickGetDeviceGUID(idx), g_info[idx].guid, sizeof g_info[idx].guid);
    const char *n = SDL_GameControllerName(g);
    snprintf(g_info[idx].name, sizeof g_info[idx].name, "%s", n ? n : "(null)");
    g_pads[idx] = g;
    enable_sensors(g);

    char ts[64];
    char sensors[64];
    ts_now(ts, sizeof ts);
    sensor_names(g, sensors, sizeof sensors);
    printf("OPEN ts=%s idx=%d inst=%d path=%s guid=%s name=%s type=%s buttons=%d axes=%d hats=%d sensors=%s\n",
           ts, idx, (int)g_info[idx].inst, g_info[idx].path, g_info[idx].guid, g_info[idx].name,
           type_name(SDL_JoystickGetType(SDL_GameControllerGetJoystick(g))),
           SDL_JoystickNumButtons(SDL_GameControllerGetJoystick(g)),
           SDL_JoystickNumAxes(SDL_GameControllerGetJoystick(g)),
           SDL_JoystickNumHats(SDL_GameControllerGetJoystick(g)),
           sensors);
    fflush(stdout);
}

static void close_pad_by_inst(SDL_JoystickID inst) {
    for (int i = 0; i < MAX_PADS; ++i) {
        if (!g_info[i].open || g_info[i].inst != inst) continue;
        char ts[64];
        ts_now(ts, sizeof ts);
        printf("REMOVE ts=%s inst=%d idx=%d path=%s guid=%s name=%s\n",
               ts, (int)inst, i, g_info[i].path, g_info[i].guid, g_info[i].name);
        fflush(stdout);
        SDL_GameControllerClose(g_pads[i]);
        g_pads[i] = NULL;
        memset(&g_info[i], 0, sizeof g_info[i]);
        return;
    }
    char ts[64];
    ts_now(ts, sizeof ts);
    printf("REMOVE_UNKNOWN ts=%s inst=%d\n", ts, (int)inst);
    fflush(stdout);
}

static int watch_cb(void *userdata, SDL_Event *e) {
    (void)userdata;
    char ts[64];
    ts_now(ts, sizeof ts);

    switch (e->type) {
    case SDL_JOYDEVICEADDED: {
        int idx = e->jdevice.which;
        printf("ADD ts=%s idx=%d\n", ts, idx);
        fflush(stdout);
        open_pad(idx);
        break;
    }
    case SDL_JOYDEVICEREMOVED: {
        SDL_JoystickID inst = e->jdevice.which;
        printf("REMOVE_REQUEST ts=%s inst=%d\n", ts, (int)inst);
        fflush(stdout);
        close_pad_by_inst(inst);
        break;
    }
    case SDL_JOYBUTTONDOWN: {
        pad_info_t *p = find_info_by_inst(e->jbutton.which);
        printf("BTN_DOWN ts=%s inst=%d idx=%d path=%s guid=%s btn=%d\n",
               ts, (int)e->jbutton.which, p ? p->idx : -1,
               p ? p->path : "", p ? p->guid : "", e->jbutton.button);
        fflush(stdout);
        break;
    }
    case SDL_JOYBUTTONUP: {
        pad_info_t *p = find_info_by_inst(e->jbutton.which);
        printf("BTN_UP ts=%s inst=%d idx=%d path=%s guid=%s btn=%d\n",
               ts, (int)e->jbutton.which, p ? p->idx : -1,
               p ? p->path : "", p ? p->guid : "", e->jbutton.button);
        fflush(stdout);
        break;
    }
    case SDL_JOYAXISMOTION: {
        pad_info_t *p = find_info_by_inst(e->jaxis.which);
        printf("AXIS ts=%s inst=%d idx=%d path=%s guid=%s axis=%d value=%d\n",
               ts, (int)e->jaxis.which, p ? p->idx : -1,
               p ? p->path : "", p ? p->guid : "", e->jaxis.axis, e->jaxis.value);
        fflush(stdout);
        break;
    }
    case SDL_JOYHATMOTION: {
        pad_info_t *p = find_info_by_inst(e->jhat.which);
        printf("HAT ts=%s inst=%d idx=%d path=%s guid=%s hat=%d value=%d\n",
               ts, (int)e->jhat.which, p ? p->idx : -1,
               p ? p->path : "", p ? p->guid : "", e->jhat.hat, e->jhat.value);
        fflush(stdout);
        break;
    }
    case SDL_CONTROLLERSENSORUPDATE: {
        int st = e->csensor.sensor & 3;
        pad_info_t *p = find_info_by_inst(e->csensor.which);
        int slot = p ? p->idx : (int)(e->csensor.which & (MAX_PADS - 1));
        Uint32 now = SDL_GetTicks();
        if (now - g_last_sensor_ms[slot][st] < 100) break; /* per device+sensor ~10 Hz */
        g_last_sensor_ms[slot][st] = now;
        printf("SENSOR ts=%s inst=%d idx=%d path=%s guid=%s type=%d data=%.3f,%.3f,%.3f\n",
               ts, (int)e->csensor.which, p ? p->idx : -1,
               p ? p->path : "", p ? p->guid : "", e->csensor.sensor,
               e->csensor.data[0], e->csensor.data[1], e->csensor.data[2]);
        fflush(stdout);
        break;
    }
    default:
        break;
    }
    return 1;
}

static void close_all_pads(void) {
    for (int i = 0; i < MAX_PADS; ++i)
        if (g_pads[i]) { SDL_GameControllerClose(g_pads[i]); g_pads[i] = NULL; }
}

static int watch_devices(void) {
    char ts[64];
    ts_now(ts, sizeof ts);
    printf("WATCH_START ts=%s\n", ts);
    fflush(stdout);
    /* Open all current gamepads and enable their sensors. */
    int n = SDL_NumJoysticks();
    for (int i = 0; i < n && i < MAX_PADS; i++)
        if (SDL_IsGameController(i)) open_pad(i);
    SDL_AddEventWatch(watch_cb, NULL);
    while (!g_stop) {
        SDL_PumpEvents();
        SDL_Delay(10);
    }
    close_all_pads();
    ts_now(ts, sizeof ts);
    printf("WATCH_STOP ts=%s\n", ts);
    fflush(stdout);
    return 0;
}

static int list_devices(void) {
    char ts[64];
    SDL_version rv;
    SDL_GetVersion(&rv);
    ts_now(ts, sizeof ts);
    printf("SDL build=%d.%d.%d runtime=%d.%d.%d list_start=%s\n",
           SDL_MAJOR_VERSION, SDL_MINOR_VERSION, SDL_PATCHLEVEL,
           rv.major, rv.minor, rv.patch, ts);

    int n = SDL_NumJoysticks();
    printf("SDL_NumJoysticks=%d\n", n);

    int gamepads = 0;
    for (int i = 0; i < n; i++) {
        char guid[64];
        guid_str(SDL_JoystickGetDeviceGUID(i), guid, sizeof guid);
        const char *name = SDL_JoystickNameForIndex(i);
        SDL_Joystick *j = SDL_JoystickOpen(i);
        printf("[joystick %d] name=%s\n", i, name ? name : "(null)");
        printf("  guid=%s vendor=0x%04x product=0x%04x version=0x%04x\n", guid,
               (unsigned)SDL_JoystickGetDeviceVendor(i), (unsigned)SDL_JoystickGetDeviceProduct(i),
               (unsigned)SDL_JoystickGetDeviceProductVersion(i));
        printf("  type=%s path=%s is_gamecontroller=%d\n",
               type_name(j ? SDL_JoystickGetType(j) : SDL_JOYSTICK_TYPE_UNKNOWN),
               SDL_JoystickPathForIndex(i) ? SDL_JoystickPathForIndex(i) : "(null)",
               SDL_IsGameController(i) ? 1 : 0);
        if (!j) {
            printf("  open=FAIL error=%s\n", SDL_GetError());
        } else {
            printf("  open=OK buttons=%d axes=%d hats=%d\n", SDL_JoystickNumButtons(j),
                   SDL_JoystickNumAxes(j), SDL_JoystickNumHats(j));
            SDL_JoystickClose(j);
        }
        if (SDL_IsGameController(i)) {
            SDL_GameController *g = SDL_GameControllerOpen(i);
            printf("  gamecontroller_open=%s\n", g ? "OK" : SDL_GetError());
            if (g) {
                int accel = SDL_GameControllerHasSensor(g, SDL_SENSOR_ACCEL);
                int gyro = SDL_GameControllerHasSensor(g, SDL_SENSOR_GYRO);
                printf("  accelerometer=%s gyroscope=%s\n", accel ? "YES" : "NO",
                       gyro ? "YES" : "NO");
                if (accel) {
                    int r = SDL_GameControllerSetSensorEnabled(g, SDL_SENSOR_ACCEL, SDL_TRUE);
                    printf("  accel_enable=%s\n", r == 0 ? "OK" : SDL_GetError());
                }
                if (gyro) {
                    int r = SDL_GameControllerSetSensorEnabled(g, SDL_SENSOR_GYRO, SDL_TRUE);
                    printf("  gyro_enable=%s\n", r == 0 ? "OK" : SDL_GetError());
                }
                SDL_Joystick *j2 = SDL_GameControllerGetJoystick(g);
                char sensors[64];
                sensor_names(g, sensors, sizeof sensors);
                ts_now(ts, sizeof ts);
                printf("DEVICE ts=%s idx=%d inst=%d path=%s guid=%s name=%s type=%s buttons=%d axes=%d hats=%d sensors=%s\n",
                       ts, i, (int)SDL_JoystickInstanceID(j2),
                       SDL_JoystickPathForIndex(i) ? SDL_JoystickPathForIndex(i) : "(null)",
                       guid, SDL_GameControllerName(g) ? SDL_GameControllerName(g) : "(null)",
                       type_name(SDL_JoystickGetType(j2)),
                       SDL_JoystickNumButtons(j2), SDL_JoystickNumAxes(j2), SDL_JoystickNumHats(j2),
                       sensors);
                SDL_GameControllerClose(g);
            }
            gamepads++;
        }
    }

    printf("-- gamepads (SDL_IsGameController) --\n");
    if (gamepads == 0) printf("  (none)\n");
    for (int i = 0; i < n; i++) {
        if (!SDL_IsGameController(i)) continue;
        const char *name = SDL_JoystickNameForIndex(i);
        printf("  pad idx=%d name=%s\n", i, name ? name : "(null)");
    }
    return 0;
}

int main(int argc, char **argv) {
    bool watch = argc > 1 && strcmp(argv[1], "--watch") == 0;
    if (SDL_Init(SDL_INIT_JOYSTICK | SDL_INIT_GAMECONTROLLER) != 0) {
        fprintf(stderr, "SDL_Init: %s\n", SDL_GetError());
        return 1;
    }
    setvbuf(stdout, NULL, _IOLBF, 0);
    signal(SIGINT, on_sig);
    signal(SIGTERM, on_sig);
    int rc;
    if (watch)
        rc = watch_devices();
    else
        rc = list_devices();
    SDL_Quit();
    return rc;
}