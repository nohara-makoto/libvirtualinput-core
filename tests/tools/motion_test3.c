/* SPDX-License-Identifier: MPL-2.0 */
/* P10 Stage 2: verify SDL3 standard sensor API returns the synthetic values.
 *
 * SDL3: SDL_SetGamepadSensorEnabled returns true on success;
 * SDL_GetGamepadSensorData returns true on success but does NOT guarantee a
 * NEW sample.  We wait (with timeout) until the values match the expected
 * physical quantities.  The nominal data rate is 0.0 (unknown) by design and
 * is NOT a failure; we measure the actual update frequency instead.
 */
#define _GNU_SOURCE
#include <SDL3/SDL.h>

#include <math.h>
#include <stdio.h>

#if defined(SDL_VERSION_ATLEAST) && SDL_VERSION_ATLEAST(3, 5, 0)
#define VINPUT_JOY_INSTANCE(j) SDL_JoystickInstanceID(j)
#define VINPUT_GP_JOYSTICK(g) SDL_GamepadGetJoystick(g)
#else
#define VINPUT_JOY_INSTANCE(j) SDL_GetJoystickID(j)
#define VINPUT_GP_JOYSTICK(g) SDL_GetGamepadJoystick(g)
#endif

static int close_to(float a, float e) { return fabsf(a - e) < 0.05f; }
static int match_a(const float *a, const float *g) {
    return close_to(a[0], 4.903f) && close_to(a[1], -2.452f) && close_to(a[2], 9.807f) &&
           close_to(g[0], 1.5708f) && close_to(g[1], -0.7854f) && close_to(g[2], 3.1416f);
}
static int match_b(const float *a, const float *g) {
    return close_to(a[0], -4.903f) && close_to(a[1], 2.452f) && close_to(a[2], -9.807f) &&
           close_to(g[0], -1.5708f) && close_to(g[1], 0.7854f) && close_to(g[2], -3.1416f);
}

int main(void) {
    if (!SDL_Init(SDL_INIT_GAMEPAD)) {
        fprintf(stderr, "SDL_Init: %s\n", SDL_GetError());
        return 1;
    }
    int n = 0;
    SDL_JoystickID *ids = SDL_GetJoysticks(&n);
    SDL_JoystickID gi = 0;
    for (int i = 0; i < n; i++) {
        SDL_Gamepad *g = SDL_OpenGamepad(ids[i]);
        if (!g) continue;
        if (SDL_GamepadHasSensor(g, SDL_SENSOR_ACCEL)) gi = ids[i];
        SDL_CloseGamepad(g);
    }
    SDL_free(ids);
    if (!gi) { fprintf(stderr, "no accelerometer gamepad\n"); return 2; }

    SDL_Gamepad *g = SDL_OpenGamepad(gi);
    if (!g) { fprintf(stderr, "open: %s\n", SDL_GetError()); return 2; }
    bool ea = SDL_SetGamepadSensorEnabled(g, SDL_SENSOR_ACCEL, true);
    bool eg = SDL_SetGamepadSensorEnabled(g, SDL_SENSOR_GYRO, true);
    printf("accel_enable=%d gyro_enable=%d\n", ea, eg);
    if (!ea || !eg) { fprintf(stderr, "enable failed: %s\n", SDL_GetError()); SDL_CloseGamepad(g); return 3; }

    float accel[3] = { 0, 0, 0 }, gyro[3] = { 0, 0, 0 };
    Uint64 start = SDL_GetTicks();
    int got_any = 0, seen_a = 0, seen_b = 0, updates = 0, events = 0;
    SDL_JoystickID gid = VINPUT_JOY_INSTANCE(VINPUT_GP_JOYSTICK(g));
    while (SDL_GetTicks() - start < 6000) {
        SDL_Event ev; int guard = 0;
        while (guard++ < 64 && SDL_WaitEventTimeout(&ev, 10)) { /* bounded pump + drain */
            if (ev.type == SDL_EVENT_GAMEPAD_SENSOR_UPDATE && ev.gsensor.sensor == SDL_SENSOR_ACCEL && ev.gsensor.which == gid)
                events++;
        }
        SDL_UpdateJoysticks();
        if (SDL_GetGamepadSensorData(g, SDL_SENSOR_ACCEL, accel, 3) &&
            SDL_GetGamepadSensorData(g, SDL_SENSOR_GYRO, gyro, 3)) {
            got_any = 1;
            updates++;
            if (match_a(accel, gyro)) seen_a = 1;
            if (match_b(accel, gyro)) seen_b = 1;
            if (seen_a && seen_b && events >= 5) break;
        }
        SDL_Delay(5);
    }
    Uint64 elapsed = SDL_GetTicks() - start;
    float arate = SDL_GetGamepadSensorDataRate(g, SDL_SENSOR_ACCEL);
    printf("accel=%.3f,%.3f,%.3f gyro=%.3f,%.3f,%.3f events=%d getter_ok=%d seenA=%d seenB=%d elapsed=%llums nominal_rate=%.1f\n",
           accel[0], accel[1], accel[2], gyro[0], gyro[1], gyro[2], events, updates, seen_a, seen_b,
           (unsigned long long)elapsed, arate);
    SDL_CloseGamepad(g);
    SDL_Quit();
    if (!got_any) { fprintf(stderr, "no sensor data (timeout)\n"); return 4; }
    if (!seen_a || !seen_b) { fprintf(stderr, "pattern not both seen (A=%d B=%d)\n", seen_a, seen_b); return 5; }
    if (events < 5) { fprintf(stderr, "too few real sensor events (%d)\n", events); return 6; }
    printf("motion ok\n");
    return 0;
}