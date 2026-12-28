/* SPDX-License-Identifier: MPL-2.0 */
// P11 FF timeline: drive SDL rumble with a scripted sequence and log
// CLOCK_MONOTONIC ms at each call/expiry.  The unmodified libvirtualhid
// adapter callback logs "rumble <lo> <hi>"; the test correlates both.
#define _GNU_SOURCE
#include <SDL.h>
#include <stdio.h>
#include <string.h>
#include <time.h>

static long mono_ms(void) {
    struct timespec ts;
    clock_gettime(CLOCK_MONOTONIC, &ts);
    return ts.tv_sec * 1000L + ts.tv_nsec / 1000000L;
}
static void pump(int ms) { /* keep SDL event loop alive without plain SDL_Delay */
    int end = (int)mono_ms() + ms;
    while ((int)mono_ms() < end) { SDL_PumpEvents(); SDL_Delay(1); }
}

static const char *want_pad_name(void) {
    return getenv("VINPUT_TEST_PAD_NAME");
}

static SDL_GameController *find_pad(void) {
    int n = SDL_NumJoysticks();
    const char *want = want_pad_name();
    if (want) {
        // Strict device selection: when VINPUT_TEST_PAD_NAME is set it must
        // match the SDL device name exactly; no substring match and no
        // fallback to another device.
        for (int i = 0; i < n; i++) {
            SDL_GameController *c = SDL_GameControllerOpen(i);
            if (!c) continue;
            const char *nm = SDL_GameControllerNameForIndex(i);
            if (nm && strcmp(nm, want) == 0) return c;
            SDL_GameControllerClose(c);
        }
        return NULL;
    }
    for (int i = 0; i < n; i++) {
        SDL_GameController *c = SDL_GameControllerOpen(i);
        if (!c) continue;
        const char *nm = SDL_GameControllerNameForIndex(i);
        if (nm && (strstr(nm, "Switch Pro") || strstr(nm, "Pro Controller"))) return c;
        SDL_GameControllerClose(c);
    }
    for (int i = 0; i < n; i++) {
        SDL_GameController *c = SDL_GameControllerOpen(i);
        if (!c) continue;
        if (SDL_GameControllerHasSensor(c, SDL_SENSOR_ACCEL)) return c;
        SDL_GameControllerClose(c);
    }
    return NULL;
}

static void one(SDL_GameController *g, const char *label, Uint16 lo, Uint16 hi, Uint32 dur) {
    long t0 = mono_ms();
    int r = SDL_GameControllerRumble(g, lo, hi, dur);
    printf("CALL %-14s lo=%u hi=%u dur=%u t=%ld rc=%d\n", label, lo, hi, dur, t0, r);
    pump(dur + 50);
    printf("END  %-14s t=%ld\n", label, mono_ms());
}

int main(void) {
    if (SDL_Init(SDL_INIT_JOYSTICK | SDL_INIT_GAMECONTROLLER) != 0) { fprintf(stderr,"SDL_Init: %s\n", SDL_GetError()); return 1; }
    SDL_GameController *g = find_pad();
    if (!g) { fprintf(stderr,"no gamepad\n"); return 2; }
    printf("PAD %s\n", SDL_GameControllerName(g));

    /* 1) amplitude 0/10/25/50/75/100% (both motors), 500 ms */
    one(g,"amp-0",0,0,500);
    one(g,"amp-10",6554,6554,500);
    one(g,"amp-25",16384,16384,500);
    one(g,"amp-50",32768,32768,500);
    one(g,"amp-75",49152,49152,500);
    one(g,"amp-100",65535,65535,500);
    /* 2) Low/High independence */
    one(g,"low-only",40000,0,500);
    one(g,"high-only",0,40000,500);
    one(g,"both-40000",40000,40000,500);
    one(g,"asym-10000-20000",10000,20000,500);
    one(g,"asym-20000-10000",20000,10000,500);
    /* 3) durations */
    one(g,"dur-100",30000,30000,100);
    one(g,"dur-500",30000,30000,500);
    one(g,"dur-1000",30000,30000,1000);
    one(g,"dur-1500",30000,30000,1500);
    one(g,"dur-2500",30000,30000,2500);
    one(g,"dur-3000",30000,30000,3000);
    one(g,"dur-5000",30000,30000,5000);
    /* 4) single 4000 ms rumble, sample every 250 ms (detect zero near 2000) */
    long t0=mono_ms(); int rc=SDL_GameControllerRumble(g,30000,30000,4000);
    printf("CALL %-14s lo=%u hi=%u dur=4000 t=%ld rc=%d\n","single-4000",30000,30000,t0,rc);
    for(int i=1;i<=16;i++){ pump(250); printf("T    %-14s t=%ld\n","single-4000",mono_ms()); }
    /* Keep the same inter-case gap (dur+50) as the one() cases so
       the natural end (t+4000) of single-4000 is recorded before
       the next case starts (needed for the stop-time verification). */
    pump(50);
    /* 5) explicit stop DURING an ongoing 5000 ms rumble */
    long t1=mono_ms(); int rc2=SDL_GameControllerRumble(g,30000,30000,5000);
    printf("CALL %-14s lo=%u hi=%u dur=5000 t=%ld rc=%d\n","stop-during",30000,30000,t1,rc2);
    pump(1000);
    long ts=mono_ms(); int rs=SDL_GameControllerRumble(g,0,0,0);
    printf("STOP %-14s t=%ld rc=%d\n","stop-during",ts,rs);
    pump(200);
    /* Consumer close record: record immediately before the close
       operation.  The validator requires it and does not treat it
       as the explicit STOP for stop-during. */
    printf("CLOSE_BEGIN close t=%ld rc=0\n", mono_ms());
    SDL_GameControllerClose(g);
    SDL_Quit();
    return 0;
}
