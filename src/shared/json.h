/* SPDX-License-Identifier: MPL-2.0 */
/* Minimal JSON reader/writer for the libvirtualinput control protocol.
 * Integers only, duplicate object keys rejected (protocol v1 §7.1). */
#ifndef VI_JSON_H
#define VI_JSON_H

#include <stddef.h>

typedef enum { J_NULL, J_BOOL, J_NUM, J_STR, J_ARR, J_OBJ } jtype;

typedef struct json_value json_value;
struct json_value {
    jtype t;
    int b;
    long long n;
    char *s;
    json_value **items;
    size_t n_items;
    char **keys;
    json_value **vals;
    size_t n_pairs;
};

/* Parse one JSON value.  Returns 0 on success, -1 on error. */
int json_parse(const char *text, size_t len, json_value **out);
void json_free(json_value *v);

const json_value *json_obj_get(const json_value *v, const char *key);
const char *json_as_str(const json_value *v);
long long json_as_num(const json_value *v, int *ok);

/* Growable output buffer. */
typedef struct {
    char *data;
    size_t len;
    size_t cap;
    int err;
} json_buf;

void jb_init(json_buf *b);
void jb_free(json_buf *b);
void jb_raw(json_buf *b, const char *s, size_t n);
void jb_str(json_buf *b, const char *s);
void jb_num(json_buf *b, long long n);
void jb_char(json_buf *b, char c);

#endif