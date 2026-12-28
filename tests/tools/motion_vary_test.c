/* SPDX-License-Identifier: MPL-2.0 */
/* Stage 26: verify a time-varying Switch Pro IMU stream reaches an SDL
 * consumer on either backend (evdev or HIDAPI/hidraw).  The producer
 * (uhid_switch_producer SP_VARY=1) alternates two portable vectors:
 *   A accel (2,-3,4) m/s^2, gyro (30,-60,90) deg/s
 *   B accel (-1,5,-2) m/s^2, gyro (-45,15,-30) deg/s
 * evdev exposes kernel-native order accel (-az,-ax,ay), gyro (-gz,-gx,gy)
 * in rad/s; HIDAPI exposes the portable vector in rad/s.  Both phases
 * must be observed (distinct, non-zero, sign-changing), with >=10 real
 * sensor events and the A button visible (button/IMU coexistence).
 */
#define _GNU_SOURCE
#include <SDL.h>
#include <math.h>
#include <stdio.h>

static int close3(const float *v, float a, float b, float c) {
    return fabsf(v[0] - a) < 0.12f && fabsf(v[1] - b) < 0.12f && fabsf(v[2] - c) < 0.12f;
}
static int is_a(const float *a, const float *g) {
    return (close3(a, 2, -3, 4) && close3(g, 0.5236f, -1.0472f, 1.5708f)) ||
           (close3(a, -4, -2, -3) && close3(g, -1.5708f, -0.5236f, -1.0472f));
}
static int is_b(const float *a, const float *g) {
    return (close3(a, -1, 5, -2) && close3(g, -0.7854f, 0.2618f, -0.5236f)) ||
           (close3(a, 2, 1, 5) && close3(g, 0.5236f, 0.7854f, 0.2618f));
}

int main(void) {
    if (SDL_Init(SDL_INIT_JOYSTICK | SDL_INIT_GAMECONTROLLER) != 0) {
        fprintf(stderr, "SDL_Init: %s\n", SDL_GetError());
        return 1;
    }
    SDL_GameController *g = NULL;
    int n = SDL_NumJoysticks();
    for (int i = 0; i < n; i++) {
        const char *name = SDL_GameControllerNameForIndex(i);
        if (name && (strstr(name, "Switch Pro") || strstr(name, "Pro Controller"))) {
            g = SDL_GameControllerOpen(i);
            if (g) break;
        }
    }
    if (!g) { fprintf(stderr, "no Switch Pro gamepad\n"); return 2; }
    const char *path = SDL_JoystickPath(SDL_GameControllerGetJoystick(g));
    int ea = SDL_GameControllerSetSensorEnabled(g, SDL_SENSOR_ACCEL, SDL_TRUE);
    int eg = SDL_GameControllerSetSensorEnabled(g, SDL_SENSOR_GYRO, SDL_TRUE);
    printf("backend=%s path=%s accel_enable=%d gyro_enable=%d\n",
           path && strstr(path, "hidraw") ? "hidapi" : "evdev",
           path ? path : "?", ea, eg);
    if (ea != 0 || eg != 0) return 3;

    float accel[3] = {0, 0, 0}, gyro[3] = {0, 0, 0}, last_a[3] = {0, 0, 0}, last_g[3] = {0, 0, 0};
    int seen_a = 0, seen_b = 0, events = 0, btn_a = 0;
    SDL_JoystickID gid = SDL_JoystickInstanceID(SDL_GameControllerGetJoystick(g));
    Uint32 start = SDL_GetTicks();
    while (SDL_GetTicks() - start < 9000) {
        SDL_Event ev;
        int guard = 0;
        while (guard++ < 64 && SDL_WaitEventTimeout(&ev, 10)) {
            if (ev.type == SDL_CONTROLLERSENSORUPDATE && ev.csensor.sensor == SDL_SENSOR_ACCEL && ev.csensor.which == gid)
                events++;
        }
        SDL_GameControllerUpdate();
        if (SDL_GameControllerGetButton(g, SDL_CONTROLLER_BUTTON_A)) btn_a = 1;
        if (SDL_GameControllerGetSensorData(g, SDL_SENSOR_ACCEL, accel, 3) == 0 &&
            SDL_GameControllerGetSensorData(g, SDL_SENSOR_GYRO, gyro, 3) == 0) {
            if (is_a(accel, gyro)) { seen_a = 1; memcpy(last_a, accel, sizeof accel); memcpy(last_g, gyro, sizeof gyro); }
            if (is_b(accel, gyro)) { seen_b = 1; memcpy(last_a, accel, sizeof accel); memcpy(last_g, gyro, sizeof gyro); }
            if (seen_a && seen_b && events >= 10) break;
        }
        SDL_Delay(5);
    }
    printf("accel=%.3f,%.3f,%.3f gyro=%.3f,%.3f,%.3f events=%d seenA=%d seenB=%d buttonA=%d\n",
           last_a[0], last_a[1], last_a[2], last_g[0], last_g[1], last_g[2], events, seen_a, seen_b, btn_a);
    SDL_GameControllerClose(g);
    SDL_Quit();
    if (!seen_a || !seen_b) { fprintf(stderr, "phase not both seen\n"); return 5; }
    if (events < 10) { fprintf(stderr, "too few sensor events\n"); return 6; }
    if (!btn_a) { fprintf(stderr, "A button not seen alongside IMU\n"); return 7; }
    printf("motion vary ok\n");
    return 0;
}
