/* SPDX-License-Identifier: MPL-2.0 */
/* P10 Stage 3d: Switch Pro conversion via SDL3 standard API.
 *
 * SDL3 port of switch_pro_sdl_test.c.  Verifies the gamepad button (A),
 * D-pad (Hat up), left-stick X, and accelerometer/gyroscope physical values.
 *
 * Producer portable input accel=(0,9.80665,0), gyro=(0,0,90 deg/s) ->
 * libvirtualhid (-Z,-X,Y) -> hid-nintendo native evdev accel=(0,0,9.80665),
 * gyro=(-1.575,0,0).  SDL 3.2.10 exposes native; SDL >= 3.4.2 applies
 * CorrectSensorData (-v[1],v[2],-v[0]) -> accel=(0,9.80665,0), gyro=(0,0,1.575).
 */
#define _GNU_SOURCE
#include <SDL3/SDL.h>

#include <math.h>
#include <stdio.h>
#include <stdlib.h>

#if defined(SDL_VERSION_ATLEAST) && SDL_VERSION_ATLEAST(3, 5, 0)
#define VINPUT_JOY_INSTANCE(j) SDL_JoystickInstanceID(j)
#define VINPUT_GP_JOYSTICK(g) SDL_GamepadGetJoystick(g)
#else
#define VINPUT_JOY_INSTANCE(j) SDL_GetJoystickID(j)
#define VINPUT_GP_JOYSTICK(g) SDL_GetGamepadJoystick(g)
#endif

static int close_to(float a, float e) { return fabsf(a - e) < 0.1f; }

int main(int argc, char **argv) {
    /* imu mode: <ax ay az gx gy gz> expected physical values (argv[1..6]). */
    int imu_mode = (argc >= 7);
    float exp_accel[3] = { 0.0f, 0.0f, 9.80665f }, exp_gyro[3] = { -1.575f, 0.0f, 0.0f };
    if (imu_mode) {
        for (int i = 0; i < 3; i++) { exp_accel[i] = strtof(argv[1 + i], NULL); exp_gyro[i] = strtof(argv[4 + i], NULL); }
    }
    if (!SDL_Init(SDL_INIT_GAMEPAD)) {
        fprintf(stderr, "SDL_Init: %s\n", SDL_GetError());
        return 1;
    }
    int n = 0;
    SDL_JoystickID *ids = SDL_GetGamepads(&n);
    SDL_Gamepad *g = NULL;
    for (int i = 0; i < n; i++) {
        SDL_Gamepad *c = SDL_OpenGamepad(ids[i]);
        if (!c) continue;
        const char *nm = SDL_GetGamepadName(c);
        if (nm && (strstr(nm, "Switch Pro") || strstr(nm, "Pro Controller"))) { g = c; break; }
        SDL_CloseGamepad(c);
    }
    if (!g) {
        for (int i = 0; i < n; i++) {
            SDL_Gamepad *c = SDL_OpenGamepad(ids[i]);
            if (!c) continue;
            if (SDL_GamepadHasSensor(c, SDL_SENSOR_ACCEL)) { g = c; break; }
            SDL_CloseGamepad(c);
        }
    }
    SDL_free(ids);
    if (!g) { fprintf(stderr, "no Switch Pro gamepad\n"); return 2; }

    SDL_SetGamepadSensorEnabled(g, SDL_SENSOR_ACCEL, true);
    SDL_SetGamepadSensorEnabled(g, SDL_SENSOR_GYRO, true);

    /* SDL >= 3.4.2 applies CorrectSensorData() for Nintendo:
     * data = (-v[1], v[2], -v[0]).  Older SDL exposes native evdev values.
     * Decide from the RUNTIME version (compile-time headers may differ). */
    int rv = SDL_GetVersion();
    int rmaj = rv / 1000000, rmin = (rv / 1000) % 1000, rmic = rv % 1000;
    int corrected = rmaj > 3 ||
                    (rmaj == 3 && (rmin > 4 || (rmin == 4 && rmic >= 2)));
    /* HIDAPI backend (hidraw path claimed): SDL reports portable sensor
     * values directly, which is exactly the corrected transform of the
     * native expectations. Treat it like the >=3.4.2 correction. */
    const char *joypath3 = SDL_GetJoystickPath(SDL_GetGamepadJoystick(g));
    int hidapi_backend = joypath3 && strstr(joypath3, "hidraw") != NULL;
    printf("backend=%s path=%s\n", hidapi_backend ? "hidapi" : "evdev", joypath3 ? joypath3 : "?");
    if (hidapi_backend && !corrected) corrected = 1;
    printf("sdl_version=%d.%d.%d corrected=%d\n", rmaj, rmin, rmic, corrected);
    printf("runtime=%d.%d.%d\n", rmaj, rmin, rmic);
    /* Default expected (non-imu mode) depends on the runtime correction. */
    if (!imu_mode) {
        if (corrected) {
            exp_accel[0] = 0.0f; exp_accel[1] = 9.80665f; exp_accel[2] = 0.0f;
            exp_gyro[0] = 0.0f; exp_gyro[1] = 0.0f; exp_gyro[2] = 1.575f;
        } else {
            exp_accel[0] = 0.0f; exp_accel[1] = 0.0f; exp_accel[2] = 9.80665f;
            exp_gyro[0] = -1.575f; exp_gyro[1] = 0.0f; exp_gyro[2] = 0.0f;
        }
    } else if (corrected) {
        /* imu mode callers pass NATIVE expected; apply the documented
         * CorrectSensorData (-v[1],v[2],-v[0]) to match the runtime. */
        float a0 = exp_accel[0], a1 = exp_accel[1], a2 = exp_accel[2];
        exp_accel[0] = -a1; exp_accel[1] = a2; exp_accel[2] = -a0;
        float g0 = exp_gyro[0], g1 = exp_gyro[1], g2 = exp_gyro[2];
        exp_gyro[0] = -g1; exp_gyro[1] = g2; exp_gyro[2] = -g0;
    }

    int a = 0, dup = 0, lx = 0;
    float accel[3] = { 0, 0, 0 }, gyro[3] = { 0, 0, 0 };
    int got = 0, ok_accel = 0, ok_gyro = 0, events = 0;
    SDL_JoystickID gid = VINPUT_JOY_INSTANCE(VINPUT_GP_JOYSTICK(g));
    Uint64 start = SDL_GetTicks();
    while (SDL_GetTicks() - start < 5000) {
        SDL_Event ev;
        int guard = 0;
        while (guard++ < 64 && SDL_WaitEventTimeout(&ev, 10)) { /* pump */
            if (ev.type == SDL_EVENT_GAMEPAD_SENSOR_UPDATE && ev.gsensor.sensor == SDL_SENSOR_ACCEL && ev.gsensor.which == gid)
                events++;
        }
        SDL_UpdateGamepads();
        a = SDL_GetGamepadButton(g, SDL_GAMEPAD_BUTTON_EAST);
        dup = SDL_GetGamepadButton(g, SDL_GAMEPAD_BUTTON_DPAD_UP);
        lx = SDL_GetGamepadAxis(g, SDL_GAMEPAD_AXIS_LEFTX);
        if (SDL_GetGamepadSensorData(g, SDL_SENSOR_ACCEL, accel, 3) &&
            SDL_GetGamepadSensorData(g, SDL_SENSOR_GYRO, gyro, 3)) {
            got = 1;
            if (corrected) {
                /* SDL >= 3.4.2 CorrectSensorData: data=(-v[1],v[2],-v[0]).
                 * native accel (0,0,9.80665) -> (0,9.80665,0);
                 * native gyro (-1.575,0,0) -> (0,0,1.575). */
                if (close_to(accel[0], exp_accel[0]) && close_to(accel[1], exp_accel[1]) && close_to(accel[2], exp_accel[2])) ok_accel = 1;
                if (close_to(gyro[0], exp_gyro[0]) && close_to(gyro[1], exp_gyro[1]) && close_to(gyro[2], exp_gyro[2])) ok_gyro = 1;
            } else {
                /* SDL 3.2.10 has no Nintendo correction: native evdev. */
                if (close_to(accel[0], exp_accel[0]) && close_to(accel[1], exp_accel[1]) && close_to(accel[2], exp_accel[2])) ok_accel = 1;
                if (close_to(gyro[0], exp_gyro[0]) && close_to(gyro[1], exp_gyro[1]) && close_to(gyro[2], exp_gyro[2])) ok_gyro = 1;
            }
            if (ok_accel && ok_gyro && a == 1 && events >= 5) break;
        }
        SDL_Delay(5);
    }
    printf("buttonA=%d dpadUp=%d leftX=%d\n", a, dup, lx);
    printf("accel=%.3f,%.3f,%.3f gyro=%.3f,%.3f,%.3f events=%d got=%d ok_accel=%d ok_gyro=%d\n",
           accel[0], accel[1], accel[2], gyro[0], gyro[1], gyro[2], events, got, ok_accel, ok_gyro);
    SDL_CloseGamepad(g);
    SDL_Quit();

    if (!imu_mode && a != 1) { fprintf(stderr, "A button not pressed\n"); return 3; }
    if (!imu_mode && dup != 1) { fprintf(stderr, "D-pad up not pressed\n"); return 6; }
    if (!imu_mode && (hidapi_backend ? (lx < 20000 || lx > 27000) : (lx < 12000 || lx > 22000))) { fprintf(stderr, "left stick X out of range (%d)\n", lx); return 4; }
    if (!got || !ok_accel || !ok_gyro) { fprintf(stderr, "sensor values mismatch\n"); return 5; }
    if (events < 5) { fprintf(stderr, "too few real sensor events (%d)\n", events); return 7; }
    printf("switch pro sdl3 ok\n");
    return 0;
}