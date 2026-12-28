/* SPDX-License-Identifier: MPL-2.0 */
/* P10 Stage 3d: verify the Switch Pro conversion via SDL2 standard API.
 *
 * The broker turns the producer's 0x30 reports into a Gamepad evdev + Motion
 * Sensor evdev.  Check the gamepad button (A), left-stick axis, and the
 * accelerometer/gyroscope physical quantities.
 *
 * Expected (from the producer's known portable state accel=(0,9.80665,0),
 * gyro=(0,0,90 deg/s)) after libvirtualhid packer (-Z,-X,Y) and hid-nintendo
 * native evdev order (accel X@0,Y@2,Z@4, gyro X@6,Y@8,Z@10):
 *   A button pressed, left stick X ~ +0.5
 *   SDL2 (no CorrectSensorData) exposes native evdev:
 *     accel = 0, 0, 9.80665 m/s^2 ; gyro = -1.575, 0, 0 rad/s
 */
#define _GNU_SOURCE
#include <SDL.h>

#include <math.h>
#include <stdio.h>
#include <stdlib.h>

static int close_to(float a, float e) { return fabsf(a - e) < 0.1f; }

int main(int argc, char **argv) {
    int adapter_mode = (argc > 1 && strcmp(argv[1], "adapter") == 0);
    /* imu mode: <ax ay az gx gy gz> expected physical values (argv[1..6]).
     * Focuses on sensor direction/quantity; skips button/stick checks. */
    int imu_mode = (argc >= 7);
    float exp_accel[3] = { 0.0f, 0.0f, 9.80665f }, exp_gyro[3] = { -1.575f, 0.0f, 0.0f };
    if (adapter_mode) {
        /* Stock upstream gamepad_adapter (70f9843) sets has_motion_sensors but
         * no accel/gyro: default portable accel (0,9.80665,0) -> native
         * (0,0,9.80665); gyro default (0,0,0).  Verify direction/quantity. */
        exp_gyro[0] = 0.0f; exp_gyro[1] = 0.0f; exp_gyro[2] = 0.0f;
    }
    if (imu_mode) {
        for (int i = 0; i < 3; i++) { exp_accel[i] = strtof(argv[1 + i], NULL); exp_gyro[i] = strtof(argv[4 + i], NULL); }
    }
    if (SDL_Init(SDL_INIT_JOYSTICK | SDL_INIT_GAMECONTROLLER) != 0) {
        fprintf(stderr, "SDL_Init: %s\n", SDL_GetError());
        return 1;
    }
    int n = SDL_NumJoysticks();
    int count = 0;
    for (int i = 0; i < n; i++) {
        const char *gn = SDL_GameControllerNameForIndex(i);
        if (gn && (strstr(gn, "Switch Pro") || strstr(gn, "Pro Controller"))) count++;
    }
    if (argc > 1 && strcmp(argv[1], "count") == 0) {
        printf("count=%d\n", count);
        SDL_Quit();
        return count >= 2 ? 0 : 1;
    }
    SDL_GameController *g = NULL;
    for (int i = 0; i < n; i++) {
        char name[128] = { 0 };
        const char *gn = SDL_GameControllerNameForIndex(i);
        if (gn) snprintf(name, sizeof(name), "%s", gn);
        if (strstr(name, "Switch Pro") || strstr(name, "Pro Controller")) {
            g = SDL_GameControllerOpen(i);
            if (g) break;
        }
    }
    if (!g) {
        /* Fallback: first gamepad with an accelerometer. */
        for (int i = 0; i < n; i++) {
            SDL_GameController *c = SDL_GameControllerOpen(i);
            if (!c) continue;
            if (SDL_GameControllerHasSensor(c, SDL_SENSOR_ACCEL)) { g = c; break; }
            SDL_GameControllerClose(c);
        }
    }
    if (!g) { fprintf(stderr, "no Switch Pro gamepad\n"); return 2; }

    /* Backend detection: with hidraw virtualization SDL claims the
     * device via HIDAPI and reports portable (uncorrected-hid) sensor
     * values with its own stick scaling; the evdev backend reports
     * kernel-native values. Expectations below are transformed to the
     * detected backend (same values the kernel produces per backend,
     * measured in P16a/P16b). */
    const char *joypath = SDL_JoystickPath(SDL_GameControllerGetJoystick(g));
    int hidapi_backend = joypath && strstr(joypath, "hidraw") != NULL;
    printf("backend=%s path=%s\n", hidapi_backend ? "hidapi" : "evdev", joypath ? joypath : "?");
    if (hidapi_backend) {
        float a0 = exp_accel[0], a1 = exp_accel[1], a2 = exp_accel[2];
        exp_accel[0] = -a1; exp_accel[1] = a2; exp_accel[2] = -a0;
        float g0 = exp_gyro[0], g1 = exp_gyro[1], g2 = exp_gyro[2];
        exp_gyro[0] = -g1; exp_gyro[1] = g2; exp_gyro[2] = -g0;
    }
    int a = 0, lx = 0, dup = 0;
    SDL_GameControllerSetSensorEnabled(g, SDL_SENSOR_ACCEL, SDL_TRUE);
    SDL_GameControllerSetSensorEnabled(g, SDL_SENSOR_GYRO, SDL_TRUE);

    float accel[3] = { 0, 0, 0 }, gyro[3] = { 0, 0, 0 };
    int got = 0, ok_accel = 0, ok_gyro = 0, events = 0;
    SDL_JoystickID gid = SDL_JoystickInstanceID(SDL_GameControllerGetJoystick(g));
    Uint32 start = SDL_GetTicks();
    while (SDL_GetTicks() - start < 5000) {
        SDL_Event ev;
        int guard = 0;
        while (guard++ < 64 && SDL_WaitEventTimeout(&ev, 10)) { /* pump */
            if (ev.type == SDL_CONTROLLERSENSORUPDATE && ev.csensor.sensor == SDL_SENSOR_ACCEL && ev.csensor.which == gid)
                events++;
        }
        SDL_GameControllerUpdate();
        a = SDL_GameControllerGetButton(g, SDL_CONTROLLER_BUTTON_A);
        lx = SDL_GameControllerGetAxis(g, SDL_CONTROLLER_AXIS_LEFTX);
        dup = SDL_GameControllerGetButton(g, SDL_CONTROLLER_BUTTON_DPAD_UP);
        if (SDL_GameControllerGetSensorData(g, SDL_SENSOR_ACCEL, accel, 3) == 0 &&
            SDL_GameControllerGetSensorData(g, SDL_SENSOR_GYRO, gyro, 3) == 0) {
            got = 1;
            /* SDL2 2.32.4 has no Nintendo CorrectSensorData: native evdev. */
            if (close_to(accel[0], exp_accel[0]) && close_to(accel[1], exp_accel[1]) && close_to(accel[2], exp_accel[2]))
                ok_accel = 1;
            if (close_to(gyro[0], exp_gyro[0]) && close_to(gyro[1], exp_gyro[1]) && close_to(gyro[2], exp_gyro[2]))
                ok_gyro = 1;
            if (ok_accel && ok_gyro && a == 1 && events >= 5) break;
        }
        SDL_Delay(5);
    }
    printf("buttonA=%d leftX=%d\n", a, lx);
    printf("accel=%.3f,%.3f,%.3f gyro=%.3f,%.3f,%.3f events=%d got=%d ok_accel=%d ok_gyro=%d\n",
           accel[0], accel[1], accel[2], gyro[0], gyro[1], gyro[2], events, got, ok_accel, ok_gyro);
    SDL_GameControllerClose(g);
    SDL_Quit();

    if (!imu_mode && a != 1) { fprintf(stderr, "A button not pressed\n"); return 3; }
    if (!imu_mode && !adapter_mode && dup != 1) { fprintf(stderr, "D-pad up not pressed\n"); return 6; }
    if (!imu_mode && !adapter_mode && (hidapi_backend ? (lx < 20000 || lx > 27000) : (lx < 12000 || lx > 22000))) { fprintf(stderr, "left stick X out of range (%d)\n", lx); return 4; }
    if (events < 5) { fprintf(stderr, "too few real sensor events (%d)\n", events); return 7; }
    if (!got || !ok_accel || !ok_gyro) { fprintf(stderr, "sensor values mismatch\n"); return 5; }
    printf("switch pro ok\n");
    return 0;
}