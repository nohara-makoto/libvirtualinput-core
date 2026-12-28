/* SPDX-License-Identifier: MPL-2.0 */
#include "json.h"

#include <stdio.h>
#include <string.h>

#define J(s) s, sizeof(s) - 1

static int failures;

#define CHECK(cond) do { if (!(cond)) { \
    fprintf(stderr, "FAIL %s:%d: %s\n", __FILE__, __LINE__, #cond); \
    failures++; } } while (0)

int main(void) {
    json_value *v = NULL;
    CHECK(json_parse(J("{\"v\":1,\"id\":2,\"ok\":true,\"result\":{}}"), &v) == 0);
    CHECK(json_as_num(json_obj_get(v, "v"), NULL) == 1);
    CHECK(json_obj_get(v, "ok") && json_obj_get(v, "ok")->b == 1);
    json_free(v);

    CHECK(json_parse(J("{\"a\":1,\"a\":2}"), &v) != 0);
    CHECK(json_parse(J("{\"a\":1.5}"), &v) != 0);
    CHECK(json_parse(J("[1,2,3]"), &v) == 0);
    CHECK(v->n_items == 3);
    json_free(v);

    CHECK(json_parse(J("\"a\\nb\\u0041\""), &v) == 0);
    CHECK(strcmp(v->s, "a\nbA") == 0);
    json_free(v);

    json_buf b;
    jb_init(&b);
    jb_raw(&b, "{\"x\":", 5);
    jb_str(&b, "q\"v");
    jb_char(&b, '}');
    CHECK(strcmp(b.data, "{\"x\":\"q\\\"v\"}") == 0);
    jb_free(&b);

    /* Deterministic fuzz: malformed input must never crash. */
    unsigned long long state = 0x9e3779b97f4a7c15ULL;
    char fuzz[128];
    for (int i = 0; i < 20000; i++) {
        size_t len = (size_t)(state % sizeof(fuzz));
        state = state * 6364136223846793005ULL + 1442695040888963407ULL;
        for (size_t j = 0; j < len; j++) {
            state = state * 6364136223846793005ULL + 1442695040888963407ULL;
            fuzz[j] = (char)(' ' + (state % 95));
        }
        json_value *tmp = NULL;
        if (json_parse(fuzz, len, &tmp) == 0) {
            CHECK(tmp != NULL);
            json_free(tmp);
        }
    }

    if (failures) {
        fprintf(stderr, "%d failure(s)\n", failures);
        return 1;
    }
    printf("json tests passed\n");
    return 0;
}