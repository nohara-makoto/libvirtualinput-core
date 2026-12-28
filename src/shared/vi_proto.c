#define _GNU_SOURCE
/* SPDX-License-Identifier: MPL-2.0 */
#include "vi_proto.h"

#include <errno.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/socket.h>
#include <sys/un.h>
#include <unistd.h>

#define VI_MAX_PACKET 65536

static int connect_unix(const char *path) {
    int fd = socket(AF_UNIX, SOCK_SEQPACKET | SOCK_CLOEXEC, 0);
    if (fd < 0) return -errno;
    struct sockaddr_un addr;
    memset(&addr, 0, sizeof(addr));
    addr.sun_family = AF_UNIX;
    if (strlen(path) >= sizeof(addr.sun_path)) {
        close(fd);
        return -ENAMETOOLONG;
    }
    strcpy(addr.sun_path, path);
    if (connect(fd, (struct sockaddr *)&addr, sizeof(addr)) != 0) {
        int e = errno;
        close(fd);
        return -e;
    }
    return fd;
}

static int send_all(int fd, const void *buf, size_t len) {
    const char *p = (const char *)buf;
    while (len > 0) {
        ssize_t n = send(fd, p, len, MSG_NOSIGNAL);
        if (n < 0) {
            if (errno == EINTR) continue;
            return -errno;
        }
        p += n;
        len -= (size_t)n;
    }
    return 0;
}

static int recv_packet(int fd, char *buf, size_t cap, int *fd_out) {
    struct iovec iov = { buf, cap };
    char cmsgbuf[CMSG_SPACE(sizeof(int) * 4)];
    memset(cmsgbuf, 0, sizeof(cmsgbuf));
    struct msghdr msg;
    memset(&msg, 0, sizeof(msg));
    msg.msg_iov = &iov;
    msg.msg_iovlen = 1;
    msg.msg_control = cmsgbuf;
    msg.msg_controllen = sizeof(cmsgbuf);
    ssize_t n;
    do {
        n = recvmsg(fd, &msg, MSG_CMSG_CLOEXEC);
    } while (n < 0 && errno == EINTR);
    if (n == 0) return -EIO;
    if (n < 0) return -errno;
    if (fd_out) {
        *fd_out = -1;
        for (struct cmsghdr *cmsg = CMSG_FIRSTHDR(&msg); cmsg;
             cmsg = CMSG_NXTHDR(&msg, cmsg)) {
            if (cmsg->cmsg_level == SOL_SOCKET && cmsg->cmsg_type == SCM_RIGHTS) {
                size_t count = (cmsg->cmsg_len - CMSG_LEN(0)) / sizeof(int);
                for (size_t i = 0; i < count; i++) {
                    int got;
                    memcpy(&got, CMSG_DATA(cmsg) + i * sizeof(int), sizeof(int));
                    if (*fd_out < 0) *fd_out = got;
                    else close(got);
                }
            }
        }
    }
    return (int)n;
}

int vi_proto_connect(const char *socket_path, uint32_t timeout_ms,
                     const char *role, int *out_fd) {
    (void)timeout_ms;
    int fd = connect_unix(socket_path);
    if (fd < 0) return fd;
    char req[256];
    int len = snprintf(req, sizeof(req),
                       "{\"v\":1,\"id\":1,\"op\":\"hello\",\"role\":\"%s\"}", role);
    if (send_all(fd, req, (size_t)len) != 0) {
        int e = errno;
        close(fd);
        return e ? -e : -EIO;
    }
    char buf[VI_MAX_PACKET];
    int n = recv_packet(fd, buf, sizeof(buf) - 1, NULL);
    if (n < 0) {
        close(fd);
        return n;
    }
    buf[n] = '\0';
    json_value *v = NULL;
    if (json_parse(buf, (size_t)n, &v) != 0) {
        close(fd);
        return -EPROTO;
    }
    const json_value *ok = json_obj_get(v, "ok");
    int rc = (ok && ok->t == J_BOOL && ok->b) ? 0 : -EACCES;
    json_free(v);
    if (rc != 0) {
        close(fd);
        return rc;
    }
    *out_fd = fd;
    return 0;
}

int vi_proto_rpc_fd(int fd, uint32_t *id_inout, const char *request,
                    json_value **reply_out, int *fd_out, int send_fd) {
    uint32_t id = ++(*id_inout);
    /* Replace the "id" field value in the request text.  Requests are built by
     * the caller with a placeholder integer at the start. */
    char *copy = strdup(request);
    if (!copy) return -ENOMEM;
    char *p = strstr(copy, "\"id\":");
    if (!p) {
        free(copy);
        return -EPROTO;
    }
    p += 5;
    char *q = p;
    while (*q >= '0' && *q <= '9') q++;
    char rebuilt[VI_MAX_PACKET];
    int rn = snprintf(rebuilt, sizeof(rebuilt), "%.*s%u%s", (int)(p - copy), copy, id, q);
    free(copy);
    if (rn < 0 || rn >= (int)sizeof(rebuilt)) return -ENOMEM;
    int rc;
    if (send_fd >= 0) {
        struct iovec iov = { rebuilt, (size_t)rn };
        char cmsgbuf[CMSG_SPACE(sizeof(int))];
        memset(cmsgbuf, 0, sizeof(cmsgbuf));
        struct msghdr msg;
        memset(&msg, 0, sizeof(msg));
        msg.msg_iov = &iov;
        msg.msg_iovlen = 1;
        msg.msg_control = cmsgbuf;
        msg.msg_controllen = sizeof(cmsgbuf);
        struct cmsghdr *cmsg = CMSG_FIRSTHDR(&msg);
        cmsg->cmsg_level = SOL_SOCKET;
        cmsg->cmsg_type = SCM_RIGHTS;
        cmsg->cmsg_len = CMSG_LEN(sizeof(int));
        memcpy(CMSG_DATA(cmsg), &send_fd, sizeof(int));
        ssize_t n;
        do { n = sendmsg(fd, &msg, MSG_NOSIGNAL); } while (n < 0 && errno == EINTR);
        rc = n < 0 ? -errno : 0;
    } else {
        rc = send_all(fd, rebuilt, (size_t)rn);
    }
    if (rc != 0) return rc;
    char buf[VI_MAX_PACKET];
    int n = recv_packet(fd, buf, sizeof(buf) - 1, fd_out);
    if (n < 0) return n;
    buf[n] = '\0';
    json_value *v = NULL;
    if (json_parse(buf, (size_t)n, &v) != 0) return -EPROTO;
    const json_value *ok = json_obj_get(v, "ok");
    if (ok && ok->t == J_BOOL && ok->b) {
        *reply_out = v;
        return 0;
    }
    int err = EIO;
    const json_value *e = json_obj_get(v, "errno");
    int is_num = 0;
    long long ev = json_as_num(e, &is_num);
    if (is_num && ev > 0) err = (int)ev;
    json_free(v);
    return -err;
}

int vi_proto_rpc(int fd, uint32_t *id_inout, const char *request,
                 json_value **reply_out, int *fd_out) {
    return vi_proto_rpc_fd(fd, id_inout, request, reply_out, fd_out, -1);
}

void vi_proto_free_reply(json_value *v) { json_free(v); }