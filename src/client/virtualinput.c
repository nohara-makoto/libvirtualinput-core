/* SPDX-License-Identifier: MPL-2.0 */
/* libvirtualinput C ABI client (protocol v1). */
#include "virtualinput.h"

#include <errno.h>
#include <pthread.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/socket.h>
#include <unistd.h>

#include "json.h"
#include "vi_proto.h"

#define VI_ABI 1
#define JB(b, s) jb_raw((b), (s), sizeof(s) - 1)
#define VI_DEFAULT_TIMEOUT_MS 2000

struct vi_context {
    int control_fd;
    uint32_t next_id;
    pthread_mutex_t lock;
    int feedback_fd;
    uint32_t feedback_seq;
};

uint32_t vi_abi_version(void) { return VI_ABI; }

static int check_struct(const void *s, uint32_t size, uint32_t abi) {
    if (!s || size < 8 || abi != VI_ABI) return -EINVAL;
    return 0;
}

static const char *default_socket(char *buf, size_t len) {
    const char *env = getenv("VINPUT_SOCKET");
    if (env && *env) return env;
    const char *rt = getenv("XDG_RUNTIME_DIR");
    if (!rt || !*rt) return NULL;
    snprintf(buf, len, "%s/libvirtualinput/control.sock", rt);
    return buf;
}

int vi_connect(const vi_options *options, vi_context **out) {
    if (!out) return -EINVAL;
    *out = NULL;
    if (options) {
        int rc = check_struct(options, options->struct_size, options->abi_version);
        if (rc != 0) return rc;
        if (options->flags != 0) return -EINVAL;
        if (options->timeout_ms > 10000) return -EINVAL;
    }
    char fallback[4096];
    const char *path = (options && options->socket_path && *options->socket_path)
                           ? options->socket_path
                           : default_socket(fallback, sizeof(fallback));
    if (!path) return -ENOENT;
    int fd = -1;
    int rc = vi_proto_connect(path, options ? options->timeout_ms : 0, "producer", &fd);
    if (rc != 0) return rc;
    vi_context *ctx = (vi_context *)calloc(1, sizeof(*ctx));
    if (!ctx) {
        close(fd);
        return -ENOMEM;
    }
    ctx->control_fd = fd;
    ctx->next_id = 1;
    ctx->feedback_fd = -1;
    ctx->feedback_seq = 0;
    pthread_mutex_init(&ctx->lock, NULL);
    *out = ctx;
    return 0;
}

static void jb_u16_array(json_buf *b, const uint16_t *v, size_t n) {
    jb_char(b, '[');
    for (size_t i = 0; i < n; i++) {
        if (i) jb_char(b, ',');
        jb_num(b, v[i]);
    }
    jb_char(b, ']');
}

static void jb_abs_array(json_buf *b, const vi_abs_desc *v, size_t n) {
    jb_char(b, '[');
    for (size_t i = 0; i < n; i++) {
        if (i) jb_char(b, ',');
        JB(b, "{\"code\":");
        jb_num(b, v[i].code);
        JB(b, ",\"min\":");
        jb_num(b, v[i].min);
        JB(b, ",\"max\":");
        jb_num(b, v[i].max);
        JB(b, ",\"fuzz\":");
        jb_num(b, v[i].fuzz);
        JB(b, ",\"flat\":");
        jb_num(b, v[i].flat);
        JB(b, ",\"resolution\":");
        jb_num(b, v[i].resolution);
        JB(b, ",\"initial\":");
        jb_num(b, v[i].initial);
        jb_char(b, '}');
    }
    jb_char(b, ']');
}

static int build_descriptor(json_buf *b, const vi_device_desc *d) {
    if (!d || d->struct_size < sizeof(*d) || d->abi_version != VI_ABI) return -EINVAL;
    if (d->kind != 1 || !d->name || !*d->name || strlen(d->name) > 79) return -EINVAL;
    JB(b, "{\"kind\":");
    jb_num(b, d->kind);
    JB(b, ",\"name\":");
    jb_str(b, d->name);
    if (d->phys) {
        JB(b, ",\"phys\":");
        jb_str(b, d->phys);
    }
    if (d->uniq) {
        JB(b, ",\"uniq\":");
        jb_str(b, d->uniq);
    }
    JB(b, ",\"bustype\":");
    jb_num(b, d->bustype);
    JB(b, ",\"vendor\":");
    jb_num(b, d->vendor);
    JB(b, ",\"product\":");
    jb_num(b, d->product);
    JB(b, ",\"version\":");
    jb_num(b, d->version);
    JB(b, ",\"keys\":");
    jb_u16_array(b, d->keys, d->key_count);
    JB(b, ",\"abs\":");
    jb_abs_array(b, d->abs, d->abs_count);
    JB(b, ",\"rel\":");
    jb_u16_array(b, d->rel, d->rel_count);
    JB(b, ",\"msc\":");
    jb_u16_array(b, d->msc, d->msc_count);
    JB(b, ",\"props\":");
    jb_u16_array(b, d->props, d->prop_count);
    JB(b, ",\"ff\":");
    jb_u16_array(b, d->ff, d->ff_count);
    JB(b, ",\"joy_buttons\":");
    jb_u16_array(b, d->joy_buttons, d->joy_button_count);
    JB(b, ",\"joy_axes\":");
    jb_u16_array(b, d->joy_axes, d->joy_axis_count);
    JB(b, ",\"ff_effects_max\":");
    jb_num(b, d->ff_effects_max);
    jb_char(b, '}');
    return b->err ? -ENOMEM : 0;
}

int vi_create(vi_context *ctx, const vi_device_desc *desc, vi_device_id *out) {
    if (!ctx || !out) return -EINVAL;
    *out = 0;
    json_buf b;
    jb_init(&b);
    JB(&b, "{\"v\":1,\"id\":0,\"op\":\"create\",\"descriptor\":");
    int rc = build_descriptor(&b, desc);
    if (rc == 0) jb_char(&b, '}');
    if (rc != 0) {
        jb_free(&b);
        return rc;
    }
    json_value *reply = NULL;
    pthread_mutex_lock(&ctx->lock);
    rc = vi_proto_rpc(ctx->control_fd, &ctx->next_id, b.data, &reply, NULL);
    pthread_mutex_unlock(&ctx->lock);
    jb_free(&b);
    if (rc != 0) return rc;
    int ok = 0;
    long long id = json_as_num(json_obj_get(json_obj_get(reply, "result"), "device_id"), &ok);
    json_free(reply);
    if (!ok || id <= 0 || id > UINT32_MAX) return -EPROTO;
    *out = (vi_device_id)id;
    return 0;
}

int vi_create_profile(vi_context *ctx, const char *profile, vi_device_id *out) {
    if (!ctx || !out || !profile) return -EINVAL;
    *out = 0;
    char req[512];
    int n = snprintf(req, sizeof(req),
                     "{\"v\":1,\"id\":0,\"op\":\"create_profile\",\"profile\":");
    json_buf b;
    jb_init(&b);
    jb_raw(&b, req, (size_t)n);
    jb_str(&b, profile);
    jb_char(&b, '}');
    json_value *reply = NULL;
    int rc;
    pthread_mutex_lock(&ctx->lock);
    rc = vi_proto_rpc(ctx->control_fd, &ctx->next_id, b.data, &reply, NULL);
    pthread_mutex_unlock(&ctx->lock);
    jb_free(&b);
    if (rc != 0) return rc;
    int ok = 0;
    long long id = json_as_num(json_obj_get(json_obj_get(reply, "result"), "device_id"), &ok);
    json_free(reply);
    if (!ok || id <= 0) return -EPROTO;
    *out = (vi_device_id)id;
    return 0;
}

int vi_submit(vi_context *ctx, vi_device_id device,
              const vi_event *events, size_t count) {
    if (!ctx || !events) return -EINVAL;
    if (count == 0 || count > 64) return -EINVAL;
    json_buf b;
    jb_init(&b);
    JB(&b, "{\"v\":1,\"id\":0,\"op\":\"submit\",\"device_id\":");
    jb_num(&b, device);
    JB(&b, ",\"events\":[");
    for (size_t i = 0; i < count; i++) {
        if (i) jb_char(&b, ',');
        jb_char(&b, '[');
        jb_num(&b, events[i].type);
        jb_char(&b, ',');
        jb_num(&b, events[i].code);
        jb_char(&b, ',');
        jb_num(&b, events[i].value);
        jb_char(&b, ']');
    }
    JB(&b, "]}");
    json_value *reply = NULL;
    int rc;
    pthread_mutex_lock(&ctx->lock);
    rc = vi_proto_rpc(ctx->control_fd, &ctx->next_id, b.data, &reply, NULL);
    pthread_mutex_unlock(&ctx->lock);
    jb_free(&b);
    if (reply) json_free(reply);
    return rc;
}

int vi_destroy(vi_context *ctx, vi_device_id device) {
    if (!ctx) return -EINVAL;
    char req[128];
    snprintf(req, sizeof(req), "{\"v\":1,\"id\":0,\"op\":\"destroy\",\"device_id\":%u}",
             (unsigned)device);
    json_value *reply = NULL;
    int rc;
    pthread_mutex_lock(&ctx->lock);
    rc = vi_proto_rpc(ctx->control_fd, &ctx->next_id, req, &reply, NULL);
    pthread_mutex_unlock(&ctx->lock);
    if (reply) json_free(reply);
    return rc;
}

int vi_get_poll_fd(vi_context *ctx) {
    if (!ctx) return -EINVAL;
    if (ctx->feedback_fd >= 0) return ctx->feedback_fd;
    json_value *reply = NULL;
    int fd = -1;
    pthread_mutex_lock(&ctx->lock);
    int rc = vi_proto_rpc(ctx->control_fd, &ctx->next_id,
                          "{\"v\":1,\"id\":0,\"op\":\"feedback_subscribe\"}",
                          &reply, &fd);
    pthread_mutex_unlock(&ctx->lock);
    if (reply) json_free(reply);
    if (rc != 0) return rc;
    ctx->feedback_fd = fd;
    return fd;
}

int vi_next_feedback(vi_context *ctx, vi_feedback *out, uint32_t out_size) {
    if (!ctx || !out || out_size < sizeof(*out)) return -EINVAL;
    if (ctx->feedback_fd < 0) return -ENOTSUP;
    char buf[4096];
    ssize_t n = recv(ctx->feedback_fd, buf, sizeof(buf) - 1, MSG_DONTWAIT);
    if (n < 0) return errno == EAGAIN ? -EAGAIN : -errno;
    if (n == 0) return -ENODEV;
    buf[n] = '\0';
    json_value *v = NULL;
    if (json_parse(buf, (size_t)n, &v) != 0) return -EPROTO;
    memset(out, 0, sizeof(*out));
    out->struct_size = sizeof(*out);
    out->kind = 1;
    int ok = 0;
    out->device_id = (uint32_t)json_as_num(json_obj_get(v, "device_id"), &ok);
    out->strong = (uint16_t)json_as_num(json_obj_get(v, "strong"), &ok);
    out->weak = (uint16_t)json_as_num(json_obj_get(v, "weak"), &ok);
    const char *seq = json_as_str(json_obj_get(v, "seq"));
    out->seq = seq ? strtoull(seq, NULL, 10) : ++ctx->feedback_seq;
    json_free(v);
    return 0;
}

void vi_disconnect(vi_context *ctx) {
    if (!ctx) return;
    if (ctx->control_fd >= 0) close(ctx->control_fd);
    if (ctx->feedback_fd >= 0) close(ctx->feedback_fd);
    pthread_mutex_destroy(&ctx->lock);
    free(ctx);
}