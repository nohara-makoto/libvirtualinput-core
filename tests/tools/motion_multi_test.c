/* SPDX-License-Identifier: MPL-2.0 */
/* P10 Stage 2 regression: two controllers with distinct known motion values.
 *
 * Verifies that two motion producers (variants A and B) are enumerated as two
 * independent SDL controllers, that each reports ITS OWN known acceleration
 * (proving per-controller value routing, not just "a sample arrived"), and
 * that SDL_CONTROLLERSENSORUPDATE events are actually received per controller.
 *
 * argv[1] = PID of producer B to kill mid-run (isolation): after the A+B
 *           verification, B is killed and the SAME consumer handles are kept;
 *           the survivor (A) must keep delivering sensor events.
 */
#define _GNU_SOURCE
#include <SDL.h>

#include <math.h>
#include <signal.h>
#include <stdio.h>
#include <stdlib.h>
#include <unistd.h>

#define MAXP 8

static int close_to(float a, float e) { return fabsf(a - e) < 0.05f; }
static int match_a(const float *a) {
    return close_to(a[0], 1.961f) && close_to(a[1], -3.923f) && close_to(a[2], 5.884f);
}
static int match_b(const float *a) {
    return close_to(a[0], -2.942f) && close_to(a[1], 4.903f) && close_to(a[2], -6.865f);
}

int main(int argc, char **argv) {
    pid_t pidb = (argc > 1) ? (pid_t)atol(argv[1]) : 0;
    if (SDL_Init(SDL_INIT_JOYSTICK | SDL_INIT_GAMECONTROLLER) != 0) {
        fprintf(stderr, "SDL_Init: %s\n", SDL_GetError());
        return 1;
    }
    int n = SDL_NumJoysticks();
    SDL_GameController *gs[MAXP];
    SDL_JoystickID ids[MAXP];
    int found = 0;
    for (int i = 0; i < n && found < MAXP; i++) {
        SDL_GameController *g = SDL_GameControllerOpen(i);
        if (!g) continue;
        if (SDL_GameControllerHasSensor(g, SDL_SENSOR_ACCEL)) {
            gs[found] = g;
            ids[found] = SDL_JoystickInstanceID(SDL_GameControllerGetJoystick(g));
            found++;
        } else {
            SDL_GameControllerClose(g);
        }
    }
    printf("controllers=%d\n", found);
    if (found < 2) { fprintf(stderr, "expected 2 controllers, got %d\n", found); return 2; }
    for (int k = 0; k < found; k++) {
        SDL_GameControllerSetSensorEnabled(gs[k], SDL_SENSOR_ACCEL, SDL_TRUE);
        SDL_GameControllerSetSensorEnabled(gs[k], SDL_SENSOR_GYRO, SDL_TRUE);
    }

    int evcount[MAXP] = { 0 }, seenA[MAXP] = { 0 }, seenB[MAXP] = { 0 };
    Uint32 start = SDL_GetTicks();
    int verified = 0;
    while (SDL_GetTicks() - start < 8000) {
        SDL_Event ev;
        int guard = 0;
        while (guard++ < 64 && SDL_WaitEventTimeout(&ev, 10)) {
            if (ev.type == SDL_CONTROLLERSENSORUPDATE && ev.csensor.sensor == SDL_SENSOR_ACCEL) {
                for (int k = 0; k < found; k++) {
                    if (ids[k] == ev.csensor.which) {
                        evcount[k]++;
                        if (match_a(ev.csensor.data)) seenA[k] = 1;
                        if (match_b(ev.csensor.data)) seenB[k] = 1;
                    }
                }
            }
        }
        SDL_GameControllerUpdate();
        int a_ok = (seenA[0] && seenB[1]) || (seenA[1] && seenB[0]);
        if (!verified && a_ok && evcount[0] >= 5 && evcount[1] >= 5) {
            verified = 1;
            printf("verified A+B ev=%d,%d\n", evcount[0], evcount[1]);
            if (pidb > 0) {
                kill(pidb, SIGKILL);
                /* Keep the same handles; wait for the survivor to advance. */
                int survivor = seenA[0] ? 0 : 1;
                int base = evcount[survivor];
                Uint32 t2 = SDL_GetTicks();
                while (SDL_GetTicks() - t2 < 3000 && evcount[survivor] < base + 5) {
                    SDL_Event e2;
                    int g2 = 0;
                    while (g2++ < 64 && SDL_WaitEventTimeout(&e2, 10)) {
                        if (e2.type == SDL_CONTROLLERSENSORUPDATE && e2.csensor.sensor == SDL_SENSOR_ACCEL) {
                            for (int k = 0; k < found; k++)
                                if (ids[k] == e2.csensor.which) evcount[k]++;
                        }
                    }
                    SDL_GameControllerUpdate();
                    SDL_Delay(5);
                }
                printf("survivor=%d ev=%d\n", survivor, evcount[survivor]);
                if (evcount[survivor] < base + 5) {
                    fprintf(stderr, "survivor stopped delivering\n");
                    return 4;
                }
                break;
            }
        }
        SDL_Delay(5);
    }
    printf("evcount=%d,%d seenA=%d,%d seenB=%d,%d\n", evcount[0], evcount[1],
           seenA[0], seenA[1], seenB[0], seenB[1]);
    for (int k = 0; k < found; k++) SDL_GameControllerClose(gs[k]);
    SDL_Quit();

    if (!verified) { fprintf(stderr, "A/B values not both seen per controller\n"); return 3; }
    if (evcount[0] < 5 || evcount[1] < 5) { fprintf(stderr, "too few sensor events\n"); return 5; }
    printf("multi ok\n");
    return 0;
}