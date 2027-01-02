# Sunshine web UI — license/NOTICE for fix candidate 8297956028 (v2 web layer + v3 notice audit)

Source: LizardByte/Sunshine exact pin 30662b32a06664afcef4a06b81cb0cbc7593e9d7
(`src_assets/common/assets/web`, Vite build via the repository root
package.json/package-lock.json).  The web UI is GPL-3.0-only; bundled
third-party components retain their own licenses.

The runtime bundle contains 18 npm packages, including transitive dependencies:
@intlify/core-base, @intlify/message-compiler, @intlify/shared, @lucide/vue,
@popperjs/core, @vue/compiler-core, @vue/compiler-dom, @vue/reactivity,
@vue/runtime-core, @vue/runtime-dom, @vue/shared, bootstrap, date-fns, marked,
vue, vue-i18n, vue-router, and vue3-simple-icons.  See
`web-THIRD-PARTY-NOTICES.md` for the per-package version/license/copyright/source
table, MIT/ISC texts, build-tooling list, lock hashes, and the extraction method.
The previous notice listed only nine direct dependencies; this updated notice and
the audit close that gap.  Build tooling (Vite/vitest/plugins) is build-time only
and is not in the runtime bundle.

Full license texts/component mapping are in this file's audit, the AIO
`licenses/` directory, `NOTICE.md`, and `docs/FILE-LICENSES.md`; Debian/runtime
package texts remain in `/usr/share/doc/<pkg>/copyright` and
`/usr/share/common-licenses/`.

AIO use: existing fixed base + read-only web asset layer.  No Sunshine binary,
libvirtualinput code, server, auth, CSRF, or browser behavior is changed.
The old public digest/tag is not replaced; this notice layer is a minimal
additional web-content change for the v3 candidate.
