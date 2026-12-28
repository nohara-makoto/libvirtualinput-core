/* Stage 12 GPU-ROOTCAUSE-1: minimal GBM/EGL probe (no wlroots).
 * Usage: gbm_probe <drm-device-path>
 * Tests gbm_create_device, bo_create (several usage sets),
 * bo_create_with_modifiers(2), dmabuf fd export, EGL image import.
 */
#include <errno.h>
#include <fcntl.h>
#include <stdint.h>
#include <stdio.h>
#include <string.h>
#include <unistd.h>
#include <gbm.h>
#include <drm.h>
#include <xf86drm.h>
#include <EGL/egl.h>
#include <EGL/eglext.h>

static void report(const char *what, int ok, int err) {
    printf("%-28s %s (errno=%d %s)\n", what, ok ? "OK" : "FAIL", err, strerror(err));
}

int main(int argc, char **argv) {
    const char *path = argc > 1 ? argv[1] : "/dev/dri/renderD128";
    int fd = open(path, O_RDWR | O_CLOEXEC);
    if (fd < 0) { perror("open"); return 1; }
    printf("device=%s fd=%d\n", path, fd);
    drmVersionPtr ver = drmGetVersion(fd);
    if (ver) printf("kernel_driver=%s version=%d.%d.%d\n", ver->name,
                    ver->version_major, ver->version_minor, ver->version_patchlevel);
    struct gbm_device *dev = gbm_create_device(fd);
    report("gbm_create_device", dev != NULL, errno);
    if (!dev) return 2;
    printf("gbm_backend=%s\n", gbm_device_get_backend_name(dev));

    struct { const char *name; uint32_t usage; } cases[] = {
        {"RENDERING", GBM_BO_USE_RENDERING},
        {"RENDERING|SCANOUT", GBM_BO_USE_RENDERING | GBM_BO_USE_SCANOUT},
        {"LINEAR", GBM_BO_USE_LINEAR},
        {"TEXTURE|RENDERING", GBM_BO_USE_WRITE | GBM_BO_USE_RENDERING},
        {"0", 0},
    };
    uint32_t XR24 = 0x34325258; /* 'XR24' */
    struct gbm_bo *first_bo = NULL;
    for (unsigned i = 0; i < sizeof(cases)/sizeof(cases[0]); i++) {
        errno = 0;
        struct gbm_bo *bo = gbm_bo_create(dev, 1280, 720, XR24, cases[i].usage);
        char label[64]; snprintf(label, sizeof(label), "bo_create[%s]", cases[i].name);
        report(label, bo != NULL, errno);
        if (bo && !first_bo) first_bo = bo;
        else if (bo) gbm_bo_destroy(bo);
    }
    /* modifiers */
    uint64_t mods[] = {0 /*LINEAR*/, 0xffffffffffffffffULL /*INVALID*/};
    for (unsigned i = 0; i < 2; i++) {
        errno = 0;
        struct gbm_bo *bo = gbm_bo_create_with_modifiers(dev, 1280, 720, XR24, &mods[i], 1);
        char label[64]; snprintf(label, sizeof(label), "bo_create_mod[%llu]",
                                 (unsigned long long)mods[i]);
        report(label, bo != NULL, errno);
        if (bo) {
            int bfd = gbm_bo_get_fd(bo);
            printf("  -> fd=%d modifier=0x%lx stride=%u handle=%u\n", bfd,
                   (unsigned long)gbm_bo_get_modifier(bo), gbm_bo_get_stride(bo),
                   gbm_bo_get_handle(bo).u32);
            if (bfd >= 0) close(bfd);
            gbm_bo_destroy(bo);
        }
    }
#ifdef GBM_BO_CREATE_WITH_MODIFIERS2
    {
        struct gbm_bo_create_modifiers2_data data = {
            .width = 1280, .height = 720, .format = XR24,
            .modifiers = mods, .count = 1, .flags = GBM_BO_USE_RENDERING,
        };
        errno = 0;
        struct gbm_bo *bo = gbm_bo_create_with_modifiers2(dev, &data);
        report("bo_create_mod2[LINEAR]", bo != NULL, errno);
        if (bo) gbm_bo_destroy(bo);
    }
#endif
    /* EGL surfaceless + dmabuf import from first successful bo */
    PFNEGLGETPLATFORMDISPLAYEXTPROC getPlatformDisplay =
        (PFNEGLGETPLATFORMDISPLAYEXTPROC)eglGetProcAddress("eglGetPlatformDisplayEXT");
    EGLDisplay dpy = EGL_NO_DISPLAY;
    if (getPlatformDisplay) {
        dpy = getPlatformDisplay(EGL_PLATFORM_GBM_MESA, dev, NULL);
        printf("eglGetPlatformDisplayEXT(GBM)=%p err=0x%x\n", (void*)dpy, eglGetError());
    }
    if (dpy == EGL_NO_DISPLAY) dpy = eglGetDisplay(dev);
    EGLBoolean ok = dpy != EGL_NO_DISPLAY && eglInitialize(dpy, NULL, NULL);
    report("eglInitialize", ok, errno);
    if (ok) {
        printf("egl_vendor=%s version=%s\n", eglQueryString(dpy, EGL_VENDOR),
               eglQueryString(dpy, EGL_VERSION));
        const char *exts = eglQueryString(dpy, EGL_EXTENSIONS);
        printf("has_dmabuf_import=%d has_image_base=%d\n",
               exts && strstr(exts, "EXT_image_dma_buf_import") != NULL,
               exts && strstr(exts, "KHR_image_base") != NULL);
        if (first_bo) {
            int bfd = gbm_bo_get_fd(first_bo);
            uint64_t mod = gbm_bo_get_modifier(first_bo);
            EGLint attribs[] = {
                EGL_WIDTH, 1280, EGL_HEIGHT, 720,
                EGL_LINUX_DRM_FOURCC_EXT, (EGLint)XR24,
                EGL_DMA_BUF_PLANE0_FD_EXT, bfd,
                EGL_DMA_BUF_PLANE0_OFFSET_EXT, 0,
                EGL_DMA_BUF_PLANE0_PITCH_EXT, (EGLint)gbm_bo_get_stride(first_bo),
                EGL_DMA_BUF_PLANE0_MODIFIER_LO_EXT, (EGLint)(mod & 0xffffffffu),
                EGL_DMA_BUF_PLANE0_MODIFIER_HI_EXT, (EGLint)(mod >> 32),
                EGL_NONE
            };
            PFNEGLCREATEIMAGEKHRPROC createImage =
                (PFNEGLCREATEIMAGEKHRPROC)eglGetProcAddress("eglCreateImageKHR");
            errno = 0;
            EGLImage img = createImage ? createImage(dpy, EGL_NO_CONTEXT, EGL_LINUX_DMA_BUF_EXT, NULL, attribs) : EGL_NO_IMAGE_KHR;
            printf("eglCreateImage(dmabuf)=%p err=0x%x\n", (void*)img, eglGetError());
            if (bfd >= 0) close(bfd);
        }
        eglTerminate(dpy);
    }
    if (first_bo) gbm_bo_destroy(first_bo);
    gbm_device_destroy(dev);
    close(fd);
    return 0;
}
