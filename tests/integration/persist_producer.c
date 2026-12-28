// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.
//
// P5 stage-1 producer driver.  Attaches to a persistent logical device by
// profile (declaring its capability descriptor), optionally submits events,
// holds the connection, or attempts an invalid attach.  Uses the raw v1 IPC
// (the C ABI is not extended in stage 1).
//
//   persist_producer <profile> attach
//   persist_producer <profile> submit:<type>:<code>:<value>
//   persist_producer <profile> hold:<ms>
//   persist_producer <profile> bad:<kind>
//
// Exit: 0 on success (including a correctly rejected bad attach), 1 otherwise.

#include <errno.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

#include "json.h"
#include "vi_proto.h"

#define JB(b, s) jb_raw((b), (s), sizeof(s) - 1)

static const char *profile_name(const char *p) {
    if (strcmp(p, "vinput-keyboard-v1") == 0) return "Virtual Keyboard";
    if (strcmp(p, "vinput-mouse-rel-v1") == 0) return "Virtual Relative Mouse";
    if (strcmp(p, "vinput-mouse-abs-v1") == 0) return "Virtual Absolute Mouse";
    return "Unknown";
}

static int profile_kind(const char *p) {
    if (strcmp(p, "vinput-keyboard-v1") == 0) return 2;
    if (strcmp(p, "vinput-mouse-rel-v1") == 0) return 3;
    if (strcmp(p, "vinput-mouse-abs-v1") == 0) return 4;
    return 0;
}

static void jb_u16(json_buf *b, const unsigned *v, int n) {
    jb_char(b, '[');
    for (int i = 0; i < n; i++) { if (i) jb_char(b, ','); jb_num(b, v[i]); }
    jb_char(b, ']');
}

static void jb_abs(json_buf *b) {
    jb_char(b, '[');
    jb_raw(b, "{\"code\":0,\"min\":0,\"max\":32767,\"fuzz\":0,\"flat\":0,\"resolution\":0,\"initial\":0}", 79);
    jb_char(b, ',');
    jb_raw(b, "{\"code\":1,\"min\":0,\"max\":32767,\"fuzz\":0,\"flat\":0,\"resolution\":0,\"initial\":0}", 79);
    jb_char(b, ']');
}

// Build the canonical descriptor JSON for a profile.  When kind_override > 0
// the declared kind is changed to exercise capability-mismatch rejection.
static void build_desc(json_buf *b, const char *profile, int kind_override) {
    static const unsigned kb_keys[] = {
        1, 15, 16, 17, 18, 19, 20, 21, 22, 23, 24, 25, 28, 29, 30, 31, 32, 33,
        34, 35, 36, 37, 38, 42, 44, 45, 46, 47, 48, 49, 50, 56, 57, 103, 105,
        106, 108, 28
    };
    static const unsigned rel_keys[] = {0, 1, 6, 8};
    static const unsigned mouse_keys[] = {272, 273, 274};
    int kind = kind_override > 0 ? kind_override : profile_kind(profile);
    JB(b, "{\"kind\":");
    jb_num(b, kind);
    JB(b, ",\"name\":");
    jb_str(b, profile_name(profile));
    JB(b, ",\"bustype\":3,\"vendor\":4660,\"product\":22136,\"version\":1,\"keys\":");
    if (kind == 2) jb_u16(b, kb_keys, (int)(sizeof(kb_keys) / sizeof(kb_keys[0])));
    else if (kind == 3 || kind == 4) jb_u16(b, mouse_keys, 3);
    else jb_char(b, '['), jb_char(b, ']');
    JB(b, ",\"rel\":");
    if (kind == 3) jb_u16(b, rel_keys, 4); else { jb_char(b, '['); jb_char(b, ']'); }
    JB(b, ",\"msc\":[],\"props\":[],\"ff\":[],\"joy_buttons\":[],\"joy_axes\":[],\"ff_effects_max\":0");
    JB(b, ",\"abs\":");
    if (kind == 4) jb_abs(b); else { jb_char(b, '['); jb_char(b, ']'); }
    jb_char(b, '}');
}

static int attach(int fd, uint32_t *id, const char *profile, int kind_override,
                  uint32_t *devid_out) {
    json_buf b;
    jb_init(&b);
    JB(&b, "{\"v\":1,\"id\":0,\"op\":\"persist_attach\",\"profile\":");
    jb_str(&b, profile);
    JB(&b, ",\"descriptor\":");
    build_desc(&b, profile, kind_override);
    jb_char(&b, '}');
    json_value *reply = NULL;
    int rc = vi_proto_rpc(fd, id, b.data, &reply, NULL);
    jb_free(&b);
    if (rc != 0) return rc;
    int ok = 0;
    uint32_t d = (uint32_t)json_as_num(json_obj_get(json_obj_get(reply, "result"), "device_id"), &ok);
    json_free(reply);
    if (!ok) return -EPROTO;
    if (devid_out) *devid_out = d;
    return 0;
}

static int detach(int fd, uint32_t *id, const char *profile) {
    char req[256];
    snprintf(req, sizeof(req),
             "{\"v\":1,\"id\":0,\"op\":\"persist_detach\",\"profile\":\"%s\"}", profile);
    json_value *reply = NULL;
    int rc = vi_proto_rpc(fd, id, req, &reply, NULL);
    if (reply) json_free(reply);
    return rc;
}

static int submit(int fd, uint32_t *id, uint32_t devid, int t, int c, int v) {
    char req[256];
    snprintf(req, sizeof(req),
             "{\"v\":1,\"id\":0,\"op\":\"submit\",\"device_id\":%u,"
             "\"events\":[[%d,%d,%d]]}",
             (unsigned)devid, t, c, v);
    json_value *reply = NULL;
    int rc = vi_proto_rpc(fd, id, req, &reply, NULL);
    if (reply) json_free(reply);
    return rc;
}

int main(int argc, char **argv) {
    setvbuf(stdout, NULL, _IOLBF, 0);
    if (argc != 3) {
        fprintf(stderr, "usage: %s <profile> <action>\n", argv[0]);
        return 1;
    }
    const char *profile = argv[1];
    const char *action = argv[2];
    const char *sock = getenv("VINPUT_SOCKET");
    if (!sock || !*sock) {
        fprintf(stderr, "VINPUT_SOCKET not set\n");
        return 1;
    }
    int fd = -1;
    int rc = vi_proto_connect(sock, 1000, "producer", &fd);
    if (rc != 0) {
        fprintf(stderr, "connect: %s\n", strerror(-rc));
        return 1;
    }
    uint32_t id = 1;
    int kind_override = 0;
    if (strncmp(action, "bad:", 4) == 0) kind_override = atoi(action + 4);

    if (kind_override > 0) {
        rc = attach(fd, &id, profile, kind_override, NULL);
        close(fd);
        if (rc != 0) {
            printf("rejected:%d\n", -rc);
            return 0; // a correctly rejected bad attach is success
        }
        printf("accepted-unexpectedly\n");
        return 1;
    }

    // Submit without ever attaching: the ownership lease must be enforced.
    if (strncmp(action, "rawsubmit:", 10) == 0) {
        unsigned devid; int t, c, v;
        if (sscanf(action + 10, "%u:%d:%d:%d", &devid, &t, &c, &v) != 4) return 1;
        rc = submit(fd, &id, devid, t, c, v);
        close(fd);
        if (rc != 0) { printf("submiterr:%d\n", -rc); return 0; }
        printf("submitok\n");
        return 0;
    }

    uint32_t devid = 0;
    rc = attach(fd, &id, profile, 0, &devid);
    if (rc != 0) {
        printf("attacherr:%d\n", -rc);
        close(fd);
        return 2;
    }
    printf("attached:%u\n", (unsigned)devid);

    if (strncmp(action, "submit:", 7) == 0) {
        int t, c, v;
        if (sscanf(action + 7, "%d:%d:%d", &t, &c, &v) != 3) return 1;
        rc = submit(fd, &id, devid, t, c, v);
        if (rc != 0) {
            fprintf(stderr, "submit: %s\n", strerror(-rc));
            close(fd);
            return 1;
        }
        printf("submitted\n");
        detach(fd, &id, profile);
    } else if (strncmp(action, "hold:", 5) == 0) {
        int ms = atoi(action + 5);
        if (ms > 0) usleep((useconds_t)ms * 1000);
        // Disconnect without detach: the device must survive.
    } else if (strcmp(action, "attach") == 0) {
        detach(fd, &id, profile);
    }
    close(fd);
    return 0;
}