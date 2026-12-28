/* SPDX-License-Identifier: MPL-2.0 */
#ifndef VI_PROTO_H
#define VI_PROTO_H

#include <stdint.h>
#include "json.h"

/* Connect a control channel and perform the hello handshake.
 * Returns 0 and the connected fd, or a negative errno. */
int vi_proto_connect(const char *socket_path, uint32_t timeout_ms,
                     const char *role, int *out_fd);

/* Send one request object and receive one reply object.  On success returns 0
 * and stores the parsed reply; *fd_out (when non-NULL) receives a received
 * SCM_RIGHTS descriptor the caller owns.  A protocol-level error reply is
 * returned as a negative errno. */
int vi_proto_rpc(int fd, uint32_t *id_inout, const char *request,
                 json_value **reply_out, int *fd_out);

int vi_proto_rpc_fd(int fd, uint32_t *id_inout, const char *request,
                    json_value **reply_out, int *fd_out, int send_fd);

void vi_proto_free_reply(json_value *v);

#endif