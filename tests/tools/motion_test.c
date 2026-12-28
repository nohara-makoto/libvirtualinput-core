/* SPDX-License-Identifier: MPL-2.0 */
/* P10 Stage 2: verify SDL2 standard sensor API returns the synthetic values.
 *
 * SDL2: SDL_GameControllerSetSensorEnabled returns 0 on success (negative on
 * error); SDL_GameControllerGetSensorData returns 0 on success.  A successful
 * call does NOT imply a NEW sample, so we wait (with timeout) until the values
 * match the expected physical quantities, distinguishing enable-failure /
 * timeout / mismatch.
 *
 * Expected (resolution 100):
 *   accel = 0.5g, -0.25g, 1g  -> 4.903, -2.452, 9.807 m/s^2
 *   gyro  = 90, -45, 180 deg/s -> 1.571, -0.785, 3.142 rad/s
 */
#define _GNU_SOURCE
#include <SDL.h>

#include <math.h>
#include <stdio.h>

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
    if (SDL_Init(SDL_INIT_JOYSTICK | SDL_INIT_GAMECONTROLLER) != 0) {
        fprintf(stderr, "SDL_Init: %s\n", SDL_GetError());
        return 1;
    }
    int n = SDL_NumJoysticks();
    int gi = -1;
    for (int i = 0; i < n; i++) {
        SDL_GameController *g = SDL_GameControllerOpen(i);
        if (!g) continue;
        if (SDL_GameControllerHasSensor(g, SDL_SENSOR_ACCEL)) gi = i;
        SDL_GameControllerClose(g);
    }
    if (gi < 0) { fprintf(stderr, "no accelerometer gamepad\n"); return 2; }

    SDL_GameController *g = SDL_GameControllerOpen(gi);
    if (!g) { fprintf(stderr, "open: %s\n", SDL_GetError()); return 2; }
    int ea = SDL_GameControllerSetSensorEnabled(g, SDL_SENSOR_ACCEL, SDL_TRUE);
    if (ea != 0) fprintf(stderr, "accel enable error: %s\n", SDL_GetError());
    int eg = SDL_GameControllerSetSensorEnabled(g, SDL_SENSOR_GYRO, SDL_TRUE);
    if (eg != 0) fprintf(stderr, "gyro enable error: %s\n", SDL_GetError());
    printf("accel_enable=%d gyro_enable=%d\n", ea, eg);
    if (ea != 0 || eg != 0) { SDL_GameControllerClose(g); return 3; }

    float accel[3] = { 0, 0, 0 }, gyro[3] = { 0, 0, 0 };
    Uint32 start = SDL_GetTicks();
    int got_any = 0, seen_a = 0, seen_b = 0, updates = 0, events = 0;
    SDL_JoystickID gid = SDL_JoystickInstanceID(SDL_GameControllerGetJoystick(g));
    while (SDL_GetTicks() - start < 6000) {
        SDL_Event ev; int guard = 0;
        while (guard++ < 64 && SDL_WaitEventTimeout(&ev, 10)) { /* bounded pump + drain */
            if (ev.type == SDL_CONTROLLERSENSORUPDATE && ev.csensor.sensor == SDL_SENSOR_ACCEL && ev.csensor.which == gid)
                events++;
        }
        SDL_GameControllerUpdate();
        if (SDL_GameControllerGetSensorData(g, SDL_SENSOR_ACCEL, accel, 3) == 0 &&
            SDL_GameControllerGetSensorData(g, SDL_SENSOR_GYRO, gyro, 3) == 0) {
            got_any = 1;
            updates++;
            if (match_a(accel, gyro)) seen_a = 1;
            if (match_b(accel, gyro)) seen_b = 1;
            if (seen_a && seen_b && events >= 5) break;
        }
        SDL_Delay(5);
    }
    Uint32 elapsed = SDL_GetTicks() - start;
    printf("accel=%.3f,%.3f,%.3f gyro=%.3f,%.3f,%.3f events=%d getter_ok=%d seenA=%d seenB=%d elapsed=%ums\n",
           accel[0], accel[1], accel[2], gyro[0], gyro[1], gyro[2], events, updates, seen_a, seen_b, elapsed);
    SDL_GameControllerClose(g);
    SDL_Quit();
    if (!got_any) { fprintf(stderr, "no sensor data (timeout)\n"); return 4; }
    if (!seen_a || !seen_b) { fprintf(stderr, "pattern not both seen (A=%d B=%d)\n", seen_a, seen_b); return 5; }
    if (events < 5) { fprintf(stderr, "too few real sensor events (%d)\n", events); return 6; }
    printf("motion ok\n");
    return 0;
}