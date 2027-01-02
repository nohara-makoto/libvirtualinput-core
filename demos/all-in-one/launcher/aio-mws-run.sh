#!/bin/sh
# SPDX-License-Identifier: MPL-2.0
# Run the MWS server from the original /moonlight-web working directory.
# The image keeps /moonlight-web/server -> /data/mws and /moonlight-web/static
# in the rootfs; the pinned MWS entrypoint uses relative paths from
# /moonlight-web.  The server directory itself remains the persistent volume.
set -u
cd /moonlight-web || exit 1
exec "${MWS_BIN:-/moonlight-web/web-server}" --disable-default-webrtc-ice-servers
