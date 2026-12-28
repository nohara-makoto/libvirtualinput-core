/* SPDX-License-Identifier: MPL-2.0 */
#include "json.h"

#include <stdio.h>
#include <stdlib.h>
#include <string.h>

typedef struct {
    const char *p;
    const char *end;
    int err;
} parser;

static json_value *parse_value(parser *ps);

static json_value *new_value(jtype t) {
    json_value *v = (json_value *)calloc(1, sizeof(*v));
    if (v) v->t = t;
    return v;
}

void json_free(json_value *v) {
    if (!v) return;
    switch (v->t) {
    case J_STR:
        free(v->s);
        break;
    case J_ARR:
        for (size_t i = 0; i < v->n_items; i++) json_free(v->items[i]);
        free(v->items);
        break;
    case J_OBJ:
        for (size_t i = 0; i < v->n_pairs; i++) {
            free(v->keys[i]);
            json_free(v->vals[i]);
        }
        free(v->keys);
        free(v->vals);
        break;
    default:
        break;
    }
    free(v);
}

static void skip_ws(parser *ps) {
    while (ps->p < ps->end && (*ps->p == ' ' || *ps->p == '\t' || *ps->p == '\n' || *ps->p == '\r'))
        ps->p++;
}

static int hex4(const char *p, unsigned *out) {
    unsigned v = 0;
    for (int i = 0; i < 4; i++) {
        char c = p[i];
        v <<= 4;
        if (c >= '0' && c <= '9') v |= (unsigned)(c - '0');
        else if (c >= 'a' && c <= 'f') v |= (unsigned)(c - 'a' + 10);
        else if (c >= 'A' && c <= 'F') v |= (unsigned)(c - 'A' + 10);
        else return -1;
    }
    *out = v;
    return 0;
}

static int parse_string_raw(parser *ps, char **out) {
    if (ps->p >= ps->end || *ps->p != '"') return -1;
    ps->p++;
    size_t cap = 32, len = 0;
    char *buf = (char *)malloc(cap);
    if (!buf) return -1;
    while (ps->p < ps->end) {
        unsigned char c = (unsigned char)*ps->p++;
        if (c == '"') {
            buf[len] = '\0';
            *out = buf;
            return 0;
        }
        if (c < 0x20) goto fail;
        if (c == '\\') {
            if (ps->p >= ps->end) goto fail;
            char e = *ps->p++;
            switch (e) {
            case '"': c = '"'; break;
            case '\\': c = '\\'; break;
            case '/': c = '/'; break;
            case 'b': c = '\b'; break;
            case 'f': c = '\f'; break;
            case 'n': c = '\n'; break;
            case 'r': c = '\r'; break;
            case 't': c = '\t'; break;
            case 'u': {
                unsigned cp;
                if (ps->end - ps->p < 4 || hex4(ps->p, &cp) != 0) goto fail;
                ps->p += 4;
                /* Encode the code point as UTF-8; surrogate pairs are not
                 * used by protocol v1 identifiers. */
                if (cp < 0x80) {
                    c = (unsigned char)cp;
                } else if (cp < 0x800) {
                    if (len + 2 >= cap) { cap *= 2; buf = (char *)realloc(buf, cap); if (!buf) return -1; }
                    buf[len++] = (char)(0xC0 | (cp >> 6));
                    buf[len++] = (char)(0x80 | (cp & 0x3F));
                    continue;
                } else {
                    if (len + 3 >= cap) { cap *= 2; buf = (char *)realloc(buf, cap); if (!buf) return -1; }
                    buf[len++] = (char)(0xE0 | (cp >> 12));
                    buf[len++] = (char)(0x80 | ((cp >> 6) & 0x3F));
                    buf[len++] = (char)(0x80 | (cp & 0x3F));
                    continue;
                }
                break;
            }
            default:
                goto fail;
            }
        }
        if (len + 1 >= cap) {
            cap *= 2;
            char *nb = (char *)realloc(buf, cap);
            if (!nb) { free(buf); return -1; }
            buf = nb;
        }
        buf[len++] = (char)c;
    }
fail:
    free(buf);
    return -1;
}

static json_value *parse_number(parser *ps) {
    const char *start = ps->p;
    if (ps->p < ps->end && *ps->p == '-') ps->p++;
    if (ps->p >= ps->end || *ps->p < '0' || *ps->p > '9') return NULL;
    if (*ps->p == '0') {
        ps->p++;
    } else {
        while (ps->p < ps->end && *ps->p >= '0' && *ps->p <= '9') ps->p++;
    }
    if (ps->p < ps->end && (*ps->p == '.' || *ps->p == 'e' || *ps->p == 'E')) return NULL;
    char tmp[32];
    size_t n = (size_t)(ps->p - start);
    if (n >= sizeof(tmp)) return NULL;
    memcpy(tmp, start, n);
    tmp[n] = '\0';
    json_value *v = new_value(J_NUM);
    if (!v) return NULL;
    v->n = strtoll(tmp, NULL, 10);
    return v;
}

static json_value *parse_array(parser *ps) {
    ps->p++; /* [ */
    json_value *v = new_value(J_ARR);
    if (!v) return NULL;
    skip_ws(ps);
    if (ps->p < ps->end && *ps->p == ']') { ps->p++; return v; }
    for (;;) {
        json_value *item = parse_value(ps);
        if (!item) { json_free(v); return NULL; }
        json_value **ni = (json_value **)realloc(v->items, (v->n_items + 1) * sizeof(*ni));
        if (!ni) { json_free(item); json_free(v); return NULL; }
        v->items = ni;
        v->items[v->n_items++] = item;
        skip_ws(ps);
        if (ps->p >= ps->end) { json_free(v); return NULL; }
        if (*ps->p == ',') { ps->p++; continue; }
        if (*ps->p == ']') { ps->p++; return v; }
        json_free(v);
        return NULL;
    }
}

static json_value *parse_object(parser *ps) {
    ps->p++; /* { */
    json_value *v = new_value(J_OBJ);
    if (!v) return NULL;
    skip_ws(ps);
    if (ps->p < ps->end && *ps->p == '}') { ps->p++; return v; }
    for (;;) {
        char *key = NULL;
        if (parse_string_raw(ps, &key) != 0) { json_free(v); return NULL; }
        skip_ws(ps);
        if (ps->p >= ps->end || *ps->p != ':') { free(key); json_free(v); return NULL; }
        ps->p++;
        json_value *val = parse_value(ps);
        if (!val) { free(key); json_free(v); return NULL; }
        for (size_t i = 0; i < v->n_pairs; i++) {
            if (strcmp(v->keys[i], key) == 0) {
                free(key);
                json_free(val);
                json_free(v);
                return NULL; /* duplicate key */
            }
        }
        char **nk = (char **)realloc(v->keys, (v->n_pairs + 1) * sizeof(*nk));
        if (!nk) { free(key); json_free(val); json_free(v); return NULL; }
        v->keys = nk;
        json_value **nv = (json_value **)realloc(v->vals, (v->n_pairs + 1) * sizeof(*nv));
        if (!nv) { free(key); json_free(val); json_free(v); return NULL; }
        v->vals = nv;
        v->keys[v->n_pairs] = key;
        v->vals[v->n_pairs] = val;
        v->n_pairs++;
        skip_ws(ps);
        if (ps->p >= ps->end) { json_free(v); return NULL; }
        if (*ps->p == ',') { ps->p++; continue; }
        if (*ps->p == '}') { ps->p++; return v; }
        json_free(v);
        return NULL;
    }
}

static json_value *parse_value(parser *ps) {
    skip_ws(ps);
    if (ps->p >= ps->end) return NULL;
    char c = *ps->p;
    if (c == '{') return parse_object(ps);
    if (c == '[') return parse_array(ps);
    if (c == '"') {
        char *s = NULL;
        if (parse_string_raw(ps, &s) != 0) return NULL;
        json_value *v = new_value(J_STR);
        if (!v) { free(s); return NULL; }
        v->s = s;
        return v;
    }
    if (c == '-' || (c >= '0' && c <= '9')) return parse_number(ps);
    if (ps->end - ps->p >= 4 && memcmp(ps->p, "true", 4) == 0) {
        ps->p += 4;
        json_value *v = new_value(J_BOOL);
        if (v) v->b = 1;
        return v;
    }
    if (ps->end - ps->p >= 5 && memcmp(ps->p, "false", 5) == 0) {
        ps->p += 5;
        return new_value(J_BOOL);
    }
    if (ps->end - ps->p >= 4 && memcmp(ps->p, "null", 4) == 0) {
        ps->p += 4;
        return new_value(J_NULL);
    }
    return NULL;
}

int json_parse(const char *text, size_t len, json_value **out) {
    parser ps = { text, text + len, 0 };
    json_value *v = parse_value(&ps);
    if (!v) return -1;
    skip_ws(&ps);
    if (ps.p != ps.end) { json_free(v); return -1; }
    *out = v;
    return 0;
}

const json_value *json_obj_get(const json_value *v, const char *key) {
    if (!v || v->t != J_OBJ) return NULL;
    for (size_t i = 0; i < v->n_pairs; i++)
        if (strcmp(v->keys[i], key) == 0) return v->vals[i];
    return NULL;
}

const char *json_as_str(const json_value *v) {
    return v && v->t == J_STR ? v->s : NULL;
}

long long json_as_num(const json_value *v, int *ok) {
    if (ok) *ok = 0;
    if (!v || v->t != J_NUM) return 0;
    if (ok) *ok = 1;
    return v->n;
}

/* ---- writer ---- */

void jb_init(json_buf *b) {
    b->cap = 256;
    b->len = 0;
    b->err = 0;
    b->data = (char *)malloc(b->cap);
    if (b->data) b->data[0] = '\0';
    else b->err = 1;
}

void jb_free(json_buf *b) {
    free(b->data);
    b->data = NULL;
    b->len = b->cap = 0;
}

static void jb_reserve(json_buf *b, size_t extra) {
    if (b->err) return;
    if (b->len + extra + 1 <= b->cap) return;
    size_t cap = b->cap ? b->cap : 256;
    while (cap < b->len + extra + 1) cap *= 2;
    char *p = (char *)realloc(b->data, cap);
    if (!p) { b->err = 1; return; }
    b->data = p;
    b->cap = cap;
}

void jb_raw(json_buf *b, const char *s, size_t n) {
    jb_reserve(b, n);
    if (b->err) return;
    memcpy(b->data + b->len, s, n);
    b->len += n;
    b->data[b->len] = '\0';
}

void jb_char(json_buf *b, char c) { jb_raw(b, &c, 1); }

void jb_str(json_buf *b, const char *s) {
    jb_char(b, '"');
    for (const unsigned char *p = (const unsigned char *)s; *p; p++) {
        switch (*p) {
        case '"': jb_raw(b, "\\\"", 2); break;
        case '\\': jb_raw(b, "\\\\", 2); break;
        case '\n': jb_raw(b, "\\n", 2); break;
        case '\r': jb_raw(b, "\\r", 2); break;
        case '\t': jb_raw(b, "\\t", 2); break;
        default:
            if (*p < 0x20) {
                char esc[7];
                snprintf(esc, sizeof(esc), "\\u%04x", *p);
                jb_raw(b, esc, 6);
            } else {
                jb_char(b, (char)*p);
            }
        }
    }
    jb_char(b, '"');
}

void jb_num(json_buf *b, long long n) {
    char tmp[32];
    int len = snprintf(tmp, sizeof(tmp), "%lld", n);
    jb_raw(b, tmp, (size_t)len);
}