/* SPDX-License-Identifier: MPL-2.0 */
/* P9: SDL3 joystick / gamepad diagnostic list + optional --watch.
 *
 * Distinguishes all joysticks (SDL_GetJoysticks) from mapped gamepads
 * (SDL_GetGamepads).  Output mirrors sdl2-list for easy comparison.
 * Uses only the public SDL3 API.
 */
#define _GNU_SOURCE
#include <SDL3/SDL.h>

#include <signal.h>
#include <stdio.h>
#include <string.h>

static volatile sig_atomic_t g_stop = 0;
static void on_sig(int s) { (void)s; g_stop = 1; }

static const char *type_name(SDL_JoystickType t) {
    switch (t) {
    case SDL_JOYSTICK_TYPE_GAMEPAD: return "gamepad";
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

static int list_devices(void) {
    int ver = SDL_GetVersion();
    printf("SDL build=%d.%d.%d runtime=%d.%d.%d\n", SDL_MAJOR_VERSION, SDL_MINOR_VERSION,
           SDL_MICRO_VERSION, SDL_VERSIONNUM_MAJOR(ver), SDL_VERSIONNUM_MINOR(ver),
           SDL_VERSIONNUM_MICRO(ver));

    int n = 0;
    SDL_JoystickID *joys = SDL_GetJoysticks(&n);
    printf("SDL_GetJoysticks=%d\n", n);
    for (int i = 0; i < n; i++) {
        SDL_JoystickID id = joys[i];
        char guid[64];
        SDL_GUIDToString(SDL_GetJoystickGUIDForID(id), guid, sizeof(guid));
        const char *name = SDL_GetJoystickNameForID(id);
        printf("[joystick %d] id=%d name=%s\n", i, id, name ? name : "(null)");
        printf("  guid=%s vendor=0x%04x product=0x%04x version=0x%04x\n", guid,
               (unsigned)SDL_GetJoystickVendorForID(id), (unsigned)SDL_GetJoystickProductForID(id),
               (unsigned)SDL_GetJoystickProductVersionForID(id));
        printf("  type=%s path=%s is_gamepad=%d\n", type_name(SDL_GetJoystickTypeForID(id)),
               SDL_GetJoystickPathForID(id) ? SDL_GetJoystickPathForID(id) : "(null)",
               SDL_IsGamepad(id) ? 1 : 0);
        SDL_Joystick *j = SDL_OpenJoystick(id);
        if (!j) {
            printf("  open=FAIL error=%s\n", SDL_GetError());
        } else {
            printf("  open=OK buttons=%d axes=%d hats=%d\n", SDL_GetNumJoystickButtons(j),
                   SDL_GetNumJoystickAxes(j), SDL_GetNumJoystickHats(j));
            SDL_CloseJoystick(j);
        }
        if (SDL_IsGamepad(id)) {
            SDL_Gamepad *g = SDL_OpenGamepad(id);
            printf("  gamepad_open=%s\n", g ? "OK" : SDL_GetError());
            if (g) {
                int accel = SDL_GamepadHasSensor(g, SDL_SENSOR_ACCEL);
                int gyro = SDL_GamepadHasSensor(g, SDL_SENSOR_GYRO);
                printf("  accelerometer=%s gyroscope=%s\n", accel ? "YES" : "NO",
                       gyro ? "YES" : "NO");
                if (accel) {
                    int r = SDL_SetGamepadSensorEnabled(g, SDL_SENSOR_ACCEL, true);
                    printf("  accel_enable=%s\n", r ? "OK" : "FAIL");
                    if (!r) printf("  accel_enable_error=%s\n", SDL_GetError());
                }
                if (gyro) {
                    int r = SDL_SetGamepadSensorEnabled(g, SDL_SENSOR_GYRO, true);
                    printf("  gyro_enable=%s\n", r ? "OK" : "FAIL");
                    if (!r) printf("  gyro_enable_error=%s\n", SDL_GetError());
                }
                SDL_CloseGamepad(g);
            }
        }
    }
    SDL_free(joys);

    int gn = 0;
    SDL_JoystickID *gps = SDL_GetGamepads(&gn);
    printf("-- gamepads (SDL_GetGamepads) --\n");
    if (gn == 0) printf("  (none)\n");
    for (int i = 0; i < gn; i++) {
        const char *name = SDL_GetGamepadNameForID(gps[i]);
        printf("  pad idx=%d id=%d name=%s\n", i, gps[i], name ? name : "(null)");
    }
    SDL_free(gps);
    return 0;
}

#define MAX_PADS 64
static SDL_Gamepad *g_pads[MAX_PADS];
/* Per-(device, sensor) throttle so accel and gyro each log ~10 Hz independently. */
static Uint64 g_last_sensor_ms[64][4];

static void open_pad(SDL_JoystickID id) {
    if (!SDL_IsGamepad(id)) return;
    SDL_Gamepad *g = SDL_OpenGamepad(id);
    if (!g) return;
    for (int i = 0; i < MAX_PADS; i++)
        if (!g_pads[i]) { g_pads[i] = g; break; }
    const char *name = SDL_GetGamepadName(g);
    printf("open pad id=%d name=%s\n", id, name ? name : "(null)");
    if (SDL_GamepadHasSensor(g, SDL_SENSOR_ACCEL))
        SDL_SetGamepadSensorEnabled(g, SDL_SENSOR_ACCEL, true);
    if (SDL_GamepadHasSensor(g, SDL_SENSOR_GYRO))
        SDL_SetGamepadSensorEnabled(g, SDL_SENSOR_GYRO, true);
}

static void close_pad_instance(SDL_JoystickID id) {
    for (int i = 0; i < MAX_PADS; i++)
        if (g_pads[i] && SDL_GetGamepadID(g_pads[i]) == id) {
            printf("close pad id=%d\n", id);
            SDL_CloseGamepad(g_pads[i]);
            g_pads[i] = NULL;
        }
}

static bool watch_cb(void *userdata, SDL_Event *e) {
    (void)userdata;
    switch (e->type) {
    case SDL_EVENT_JOYSTICK_ADDED:
        printf("add which=%d\n", e->jdevice.which);
        open_pad(e->jdevice.which);
        break;
    case SDL_EVENT_JOYSTICK_REMOVED:
        printf("remove which=%d\n", e->jdevice.which);
        close_pad_instance(e->jdevice.which);
        break;
    case SDL_EVENT_JOYSTICK_BUTTON_DOWN:
        printf("button down which=%d btn=%d\n", e->jbutton.which, e->jbutton.button);
        break;
    case SDL_EVENT_JOYSTICK_BUTTON_UP:
        printf("button up   which=%d btn=%d\n", e->jbutton.which, e->jbutton.button);
        break;
    case SDL_EVENT_JOYSTICK_AXIS_MOTION:
        printf("axis which=%d axis=%d value=%d\n", e->jaxis.which, e->jaxis.axis, e->jaxis.value);
        break;
    case SDL_EVENT_JOYSTICK_HAT_MOTION:
        printf("hat  which=%d hat=%d value=%d\n", e->jhat.which, e->jhat.hat, e->jhat.value);
        break;
    case SDL_EVENT_GAMEPAD_SENSOR_UPDATE: {
        Uint64 now = SDL_GetTicks();
        int w = e->gsensor.which & 63;
        int st = e->gsensor.sensor & 3;
        if (now - g_last_sensor_ms[w][st] < 100) break; /* per device+sensor ~10 Hz */
        g_last_sensor_ms[w][st] = now;
        printf("sensor which=%d type=%d data=%.3f,%.3f,%.3f\n", e->gsensor.which,
               e->gsensor.sensor, e->gsensor.data[0], e->gsensor.data[1],
               e->gsensor.data[2]);
        break;
    }
    default:
        break;
    }
    return true;
}

static void close_all_pads(void) {
    for (int i = 0; i < MAX_PADS; i++)
        if (g_pads[i]) { SDL_CloseGamepad(g_pads[i]); g_pads[i] = NULL; }
}

static int watch_devices(void) {
    printf("watching SDL3 devices (Ctrl+C to stop)...\n");
    int n = 0;
    SDL_JoystickID *ids = SDL_GetJoysticks(&n);
    for (int i = 0; i < n; i++) open_pad(ids[i]);
    SDL_free(ids);
    SDL_AddEventWatch(watch_cb, NULL);
    while (!g_stop) {
        SDL_PumpEvents();
        SDL_Delay(10);
    }
    close_all_pads();
    printf("\nstopped\n");
    return 0;
}

int main(int argc, char **argv) {
    bool watch = argc > 1 && strcmp(argv[1], "--watch") == 0;
    if (!SDL_Init(SDL_INIT_GAMEPAD)) {
        fprintf(stderr, "SDL_Init: %s\n", SDL_GetError());
        return 1;
    }
    signal(SIGINT, on_sig);
    int rc = watch ? watch_devices() : list_devices();
    SDL_Quit();
    return rc;
}