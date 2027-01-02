# Sunshine web UI — license/NOTICE for fix candidate 8297956028 (v2)

Source: LizardByte/Sunshine exact pin 30662b32a06664afcef4a06b81cb0cbc7593e9d7
(`src_assets/common/assets/web`, Vite build via the repository's package.json/
package-lock.json).  The web UI is GPL-3.0-only; bundled third-party components
retain their own licenses.  Full license texts/component mapping are in the AIO
`licenses/` directory and `NOTICE.md`/`docs/FILE-LICENSES.md`.

Bundled front-end dependencies include Vue 3.5.47, vue-router 5.7.1,
vue-i18n 11.5.1, @lucide/vue 1.91.0, vue3-simple-icons 16.10.0,
bootstrap 5.3.9, @intlify/message-compiler 11.5.0, date-fns 4.4.0, and
marked 18.0.12 (see the pinned package-lock.json).  Their license texts are
retained by the upstream packages/notices; this candidate does not relicense
them.

AIO use: existing fixed base + read-only web asset layer.  No Sunshine binary,
libvirtualinput code, server, auth, CSRF, or browser behavior is changed.
The old public digest/tag is not replaced.
