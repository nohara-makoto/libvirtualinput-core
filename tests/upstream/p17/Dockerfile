# SPDX-License-Identifier: MPL-2.0
# P17 Wayland bridge external-test image: headless Sway (+ labwc) with
# the runtime libraries the host-built test binaries need. The repo is
# mounted read-only at /work at run time; nothing here is part of the
# product dist.
FROM debian:trixie
RUN apt-get update -qq && \
    apt-get install -y -qq --no-install-recommends \
        sway labwc xwayland \
        libwayland-client0 libwayland-server0 libxkbcommon0 xkb-data \
        libudev1 procps python3 strace libsdl2-2.0-0 libxkbcommon0 \
        libxtst6 libevdev2 systemd dbus libpam-systemd libsdl3-0 > /tmp/apt.log 2>&1; \
    tail -5 /tmp/apt.log; \
    sway --version; labwc --version 2>/dev/null | head -1
