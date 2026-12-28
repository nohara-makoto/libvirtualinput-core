#define _GNU_SOURCE
// SPDX-License-Identifier: MPL-2.0
// Minimal wlr-screencopy (unstable) client for the CPU-only validation.
// Captures a frame from the first output into a wl_shm buffer, writes a
// PPM, and reports whether the frame is non-blank.  Exit codes: 0 = non-blank
// frame captured, 2 = frames were captured but blank/uniform, 1 = error.
#include <errno.h>
#include <fcntl.h>
#include <poll.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/mman.h>
#include <unistd.h>
#include <wayland-client.h>

#include "wlr-screencopy-unstable-v1-client-protocol.h"

struct capture {
	struct zwlr_screencopy_frame_v1 *frame;
	struct wl_shm *shm;
	struct wl_buffer *buffer;
	struct wl_shm_pool *pool;
	void *data;
	int fd;
	size_t size;
	uint32_t width, height, stride, format;
	int have_buffer;
	int y_invert;
	int ready;
	int failed;
};

struct global_state {
	struct zwlr_screencopy_manager_v1 *manager;
	struct wl_output *output;
	struct wl_shm *shm;
};

static void shm_format(void *data, struct wl_shm *shm, uint32_t format)
{
	(void)data;
	(void)shm;
	(void)format;
}

static const struct wl_shm_listener shm_listener = { .format = shm_format };

static void registry_global(void *data, struct wl_registry *registry,
			   uint32_t name, const char *interface, uint32_t version)
{
	struct global_state *gs = data;

	if (strcmp(interface, zwlr_screencopy_manager_v1_interface.name) == 0) {
		uint32_t v = version < 3 ? version : 3;
		gs->manager = wl_registry_bind(registry, name,
					       &zwlr_screencopy_manager_v1_interface, v);
	} else if (strcmp(interface, wl_output_interface.name) == 0) {
		if (!gs->output)
			gs->output = wl_registry_bind(registry, name,
						      &wl_output_interface,
						      version < 4 ? version : 4);
	} else if (strcmp(interface, wl_shm_interface.name) == 0) {
		gs->shm = wl_registry_bind(registry, name, &wl_shm_interface, 1);
		wl_shm_add_listener(gs->shm, &shm_listener, NULL);
	}
}

static void registry_global_remove(void *data, struct wl_registry *registry,
				  uint32_t name)
{
	struct global_state *gs = data;
	(void)registry;
	(void)name;
	(void)gs;
}

static const struct wl_registry_listener registry_listener = {
	registry_global,
	registry_global_remove,
};

static void frame_buffer(void *data, struct zwlr_screencopy_frame_v1 *frame,
			 uint32_t format, uint32_t width, uint32_t height,
			 uint32_t stride)
{
	struct capture *c = data;
	int fd;
	size_t size;

	(void)frame;
	fprintf(stderr, "frame: buffer format=%u %ux%u stride=%u\n", format, width,
		height, stride);
	if (c->have_buffer)
		return;
	if (format != WL_SHM_FORMAT_ARGB8888 && format != WL_SHM_FORMAT_XRGB8888 &&
		format != 0x34324742u /* BGRA8888 (NVIDIA/labwc dmabuf-format value */ &&
		format != 0x34325242u /* ABGR8888 */) {
		fprintf(stderr, "unsupported wl_shm format %u\n", format);
		c->failed = 1;
		return;
	}
	if (width == 0 || height == 0 || stride == 0)
		return;
	fd = memfd_create("wlr-screencopy-capture", MFD_CLOEXEC);
	if (fd < 0) {
		perror("memfd_create");
		c->failed = 1;
		return;
	}
	size = (size_t)stride * height;
	if (ftruncate(fd, (off_t)size) < 0) {
		perror("ftruncate");
		close(fd);
		c->failed = 1;
		return;
	}
	c->data = mmap(NULL, size, PROT_READ | PROT_WRITE, MAP_SHARED, fd, 0);
	if (c->data == MAP_FAILED) {
		perror("mmap");
		close(fd);
		c->failed = 1;
		return;
	}
	c->fd = fd;
	c->size = size;
	c->width = width;
	c->height = height;
	c->stride = stride;
	c->format = format;
	c->pool = wl_shm_create_pool(c->shm, fd, (int32_t)size);
	c->buffer = wl_shm_pool_create_buffer(c->pool, 0, width, height, stride,
					     format);
	c->have_buffer = 1;
}

static void frame_flags(void *data, struct zwlr_screencopy_frame_v1 *frame,
			uint32_t flags)
{
	struct capture *c = data;
	(void)frame;
	fprintf(stderr, "frame: flags=%u y_invert=%d\n", flags,
		(flags & ZWLR_SCREENCOPY_FRAME_V1_FLAGS_Y_INVERT) != 0);
	c->y_invert = (flags & ZWLR_SCREENCOPY_FRAME_V1_FLAGS_Y_INVERT) != 0;
}

static void frame_ready(void *data, struct zwlr_screencopy_frame_v1 *frame,
			uint32_t tv_sec_hi, uint32_t tv_sec_lo,
			uint32_t tv_nsec)
{
	struct capture *c = data;
	(void)frame;
	fprintf(stderr, "frame: ready\n");
	(void)tv_sec_hi;
	(void)tv_sec_lo;
	(void)tv_nsec;
	c->ready = 1;
}

static void frame_failed(void *data, struct zwlr_screencopy_frame_v1 *frame)
{
	struct capture *c = data;
	(void)frame;
	fprintf(stderr, "frame: failed\n");
	c->failed = 1;
}

static void frame_buffer_done(void *data, struct zwlr_screencopy_frame_v1 *frame)
{
	struct capture *c = data;
	(void)frame;
	fprintf(stderr, "frame: buffer_done have_buffer=%d\n", c->have_buffer);
	if (c->have_buffer && !c->ready && !c->failed)
		zwlr_screencopy_frame_v1_copy(c->frame, c->buffer);
}

static void frame_dmabuf(void *data, struct zwlr_screencopy_frame_v1 *frame,
			 uint32_t format, uint32_t width, uint32_t height)
{
	struct capture *c = data;
	(void)frame;
	fprintf(stderr, "frame: dmabuf format=%u %ux%u\n", format, width, height);
	(void)c;
}

static const struct zwlr_screencopy_frame_v1_listener frame_listener = {
	.buffer = frame_buffer,
	.linux_dmabuf = frame_dmabuf,
	.flags = frame_flags,
	.ready = frame_ready,
	.failed = frame_failed,
	.buffer_done = frame_buffer_done,
};

static int wait_display(struct wl_display *display, int timeout_ms)
{
	struct pollfd pfd;
	int ret;

	/* Flush queued requests (e.g. frame.copy) before waiting for the
	 * server's reply; otherwise polling the display fd can deadlock. */
	wl_display_flush(display);
	pfd.fd = wl_display_get_fd(display);
	pfd.events = POLLIN;
	ret = poll(&pfd, 1, timeout_ms);
	if (ret < 0)
		return -1;
	if (ret == 0)
		return 0;
	if (!(pfd.revents & POLLIN))
		return 0;
	if (wl_display_dispatch(display) < 0)
		return -1;
	return 1;
}

static int write_ppm(const char *path, struct capture *c)
{
	FILE *f = fopen(path, "wb");
	uint32_t w = c->width, h = c->height;
	uint32_t y, x;
	int ok = 1;

	if (!f)
		return -1;
	fprintf(f, "P6\n%u %u\n255\n", w, h);
	for (y = 0; y < h; y++) {
		uint32_t row = c->y_invert ? (h - 1 - y) : y;
		const uint32_t *line = (const uint32_t *)
			((const uint8_t *)c->data + (size_t)row * c->stride);
		for (x = 0; x < w; x++) {
			uint32_t p = line[x];
			uint8_t r = (p >> 16) & 0xff;
			uint8_t g = (p >> 8) & 0xff;
			uint8_t b = p & 0xff;
			if (fputc(r, f) == EOF || fputc(g, f) == EOF ||
			    fputc(b, f) == EOF) {
				ok = 0;
				break;
			}
		}
		if (!ok)
			break;
	}
	fclose(f);
	return ok ? 0 : -1;
}

static int analyze(struct capture *c, char *summary, size_t n)
{
	uint32_t *px = c->data;
	uint32_t w = c->width, h = c->height;
	uint32_t total = w * h;
	uint32_t hist[32768];
	uint32_t first, same = 0, buckets = 0;
	uint32_t i;

	memset(hist, 0, sizeof(hist));
	if (total == 0)
		return snprintf(summary, n, "empty frame") < 0 ? -1 : 0;
	first = px[0];
	for (i = 0; i < total; i++) {
		uint32_t p = px[i];
		uint32_t r = (p >> 16) & 0xff;
		uint32_t g = (p >> 8) & 0xff;
		uint32_t b = p & 0xff;
		uint32_t idx = ((r >> 4) << 8) | ((g >> 4) << 4) | (b >> 4);
		hist[idx]++;
		if (p == first)
			same++;
	}
	for (i = 0; i < 32768; i++)
		if (hist[i])
			buckets++;
	return snprintf(summary, n,
			"size=%ux%u format=%u stride=%u y_invert=%d first_eq=%.4f distinct_buckets=%u",
			w, h, c->format, c->stride, c->y_invert,
			total ? (double)same / total : 1.0, buckets) < 0
			? -1 : 0;
}

static void cleanup_capture(struct capture *c)
{
	if (c->frame)
		zwlr_screencopy_frame_v1_destroy(c->frame);
	if (c->buffer)
		wl_buffer_destroy(c->buffer);
	if (c->pool)
		wl_shm_pool_destroy(c->pool);
	if (c->data && c->data != MAP_FAILED)
		munmap(c->data, c->size);
	if (c->fd >= 0)
		close(c->fd);
	memset(c, 0, sizeof(*c));
}

int main(int argc, char **argv)
{
	const char *out_path = "/tmp/screencopy.ppm";
	int attempts = 10;
	int timeout_ms = 3000;
	struct wl_display *display;
	struct wl_registry *registry;
	struct global_state gs = { 0 };
	char summary[256];
	int i, non_blank = 0;

	if (argc > 1)
		out_path = argv[1];
	if (argc > 2)
		attempts = atoi(argv[2]);
	if (argc > 3)
		timeout_ms = atoi(argv[3]);

	display = wl_display_connect(NULL);
	if (!display) {
		fprintf(stderr, "cannot connect to Wayland display\n");
		return 1;
	}
	registry = wl_display_get_registry(display);
	wl_registry_add_listener(registry, &registry_listener, &gs);
	if (wl_display_roundtrip(display) < 0 || wl_display_roundtrip(display) < 0) {
		fprintf(stderr, "registry roundtrip failed\n");
		return 1;
	}
	if (!gs.manager || !gs.output || !gs.shm) {
		fprintf(stderr, "missing screencopy manager/output/wl_shm\n");
		return 1;
	}
	fprintf(stderr, "screencopy manager/output/wl_shm bound\n");

	for (i = 0; i < attempts; i++) {
		struct capture c = { 0 };
		int elapsed = 0;

		c.shm = gs.shm;
		c.frame = zwlr_screencopy_manager_v1_capture_output(gs.manager, 0, gs.output);
		if (!c.frame) {
			fprintf(stderr, "capture_output failed\n");
			return 1;
		}
		zwlr_screencopy_frame_v1_add_listener(c.frame, &frame_listener, &c);
		wl_display_flush(display);

		while (!c.ready && !c.failed && elapsed < timeout_ms) {
			int r = wait_display(display, 200);
			if (r < 0) {
				fprintf(stderr, "dispatch error\n");
				cleanup_capture(&c);
				return 1;
			}
			elapsed += 200;
		}

		if (c.ready) {
			if (write_ppm(out_path, &c) < 0) {
				fprintf(stderr, "write ppm failed\n");
				cleanup_capture(&c);
				return 1;
			}
			if (analyze(&c, summary, sizeof(summary)) < 0) {
				cleanup_capture(&c);
				return 1;
			}
			/* A blank/uniform desktop is not a valid screen check. */
			non_blank = (strstr(summary, "distinct_buckets=1") == NULL &&
				     strstr(summary, "first_eq=1.0000") == NULL);
			printf("attempt=%d %s non_blank=%s\n", i + 1, summary,
			       non_blank ? "yes" : "no");
			fflush(stdout);
			cleanup_capture(&c);
			if (non_blank)
				return 0;
		} else if (c.failed) {
			printf("attempt=%d capture failed\n", i + 1);
			fflush(stdout);
			cleanup_capture(&c);
		} else {
			printf("attempt=%d timeout\n", i + 1);
			fflush(stdout);
			cleanup_capture(&c);
		}
	}

	fprintf(stderr, "no non-blank frame after %d attempts\n", attempts);
	return 2;
}