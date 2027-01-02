# Sunshine web UI — third-party notices / license audit (candidate 8297956028 v2→v3)

This file is the per-asset npm dependency notice for the web dist built from
the exact Sunshine pin below.  It is generated from the built module list
(`sunshine-esm-stats.json` → `node_modules/...` module paths) and the pinned
root `package.json`/`package-lock.json`; the 18 runtime bundle packages and
their licenses/copyright/source are listed.  The build-tooling section is
separate because Vite/vitest/plugin packages are build-time only and are not
in the runtime bundle.

- Sunshine source pin: `30662b32a06664afcef4a06b81cb0cbc7593e9d7`
- Source tree: `LizardByte/Sunshine` (same tree as `SunshineStream/Sunshine`)
  `src_assets/common/assets/web`, root `package.json`/`package-lock.json`.
- Root package.json SHA-256: `e538b684b64110231249783551ba021d671576a5e2e465bbea9e525bc17e39ce`
- Root package-lock.json SHA-256: `f42ddfc23607567e9058085c1ea153bb81cd68fb6bf0d364bd22027de39538c2`
- sunshine-esm-stats.json SHA-256: `61129a268637f8e3d1d8e4db0a7c912e1a8124ea91689fd4aea375e9fd66b8df`
- Build: `npm ci --no-audit --no-fund && npm run build` (Vite 8.4.2,
  package-lock pinned).  Toolchain used: Node v20.19.2 / npm 9.2.0.
  Node emitted EBADENGINE warnings for the pinned engines; the build succeeded.
  See `web-build/README.md` for the exact reproduction environment/commands.
- Runtime bundle: 18 packages (table below).  Build tooling: root devDependencies
  (table at the end), not present in the runtime bundle.

## Runtime bundle packages (18)

| Package | Version | License | Copyright / attribution | Source / distribution | License file |
|---|---|---|---|---|---|
| `@intlify/core-base` | 11.5.1 | MIT | Copyright (c) 2020 kazuya kawaguchi | https://github.com/intlify/vue-i18n.git | LICENSE |
| `@intlify/message-compiler` | 11.5.1 | MIT | Copyright (c) 2020 kazuya kawaguchi | https://github.com/intlify/vue-i18n.git | LICENSE |
| `@intlify/shared` | 11.5.1 | MIT | Copyright (c) 2020 kazuya kawaguchi | https://github.com/intlify/vue-i18n.git | LICENSE |
| `@lucide/vue` | 1.91.0 | ISC | Copyright (c) 2026 Lucide Icons and Contributors | https://github.com/lucide-icons/lucide.git | LICENSE |
| `@popperjs/core` | 2.11.8 | MIT | Copyright (c) 2019 Federico Zivolo | https://github.com/popperjs/popper-core | LICENSE.md |
| `@vue/compiler-core` | 3.5.47 | MIT | Copyright (c) 2018-present, Yuxi (Evan) You | https://github.com/vuejs/core.git | LICENSE |
| `@vue/compiler-dom` | 3.5.47 | MIT | Copyright (c) 2018-present, Yuxi (Evan) You | https://github.com/vuejs/core.git | LICENSE |
| `@vue/reactivity` | 3.5.47 | MIT | Copyright (c) 2018-present, Yuxi (Evan) You | https://github.com/vuejs/core.git | LICENSE |
| `@vue/runtime-core` | 3.5.47 | MIT | Copyright (c) 2018-present, Yuxi (Evan) You | https://github.com/vuejs/core.git | LICENSE |
| `@vue/runtime-dom` | 3.5.47 | MIT | Copyright (c) 2018-present, Yuxi (Evan) You | https://github.com/vuejs/core.git | LICENSE |
| `@vue/shared` | 3.5.47 | MIT | Copyright (c) 2018-present, Yuxi (Evan) You | https://github.com/vuejs/core.git | LICENSE |
| `bootstrap` | 5.3.9 | MIT | Copyright (c) 2011-2026 The Bootstrap Authors | https://github.com/twbs/bootstrap.git | LICENSE |
| `date-fns` | 4.4.0 | MIT | Copyright (c) 2021 Sasha Koss and Lesha Koss https://kossnocorp.mit-license.org | https://github.com/date-fns/date-fns | LICENSE.md |
| `marked` | 18.0.12 | MIT | Copyright (c) 2018+, MarkedJS (https://github.com/markedjs/) | https://github.com/markedjs/marked.git | LICENSE |
| `vue` | 3.5.47 | MIT | Copyright (c) 2018-present, Yuxi (Evan) You | https://github.com/vuejs/core.git | LICENSE |
| `vue-i18n` | 11.5.1 | MIT | Copyright (c) 2020 kazuya kawaguchi | https://github.com/intlify/vue-i18n.git | LICENSE |
| `vue-router` | 5.7.1 | MIT | Copyright (c) 2019-present Eduardo San Martin Morote | https://github.com/vuejs/router.git | LICENSE |
| `vue3-simple-icons` | 16.10.0 | MIT | Copyright (c) MainVest Inc. | https://registry.npmjs.org/vue3-simple-icons | LICENSE |

The bundle's module list was extracted from `sunshine-esm-stats.json`
(`modules[].name` paths containing `node_modules/`); the table is the exact
set of npm packages in the runtime bundle, not a guess.  The pinned
`package-lock.json` resolves the versions/nested paths shown above.

## License texts

### MIT

```text
MIT License

Copyright (c) See the per-package copyright above and the upstream LICENSE file.

Permission is hereby granted, free of charge, to any person obtaining a copy
of this software and associated documentation files (the "Software"), to deal
in the Software without restriction, including without limitation the rights
to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
copies of the Software, and to permit persons to whom the Software is
furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in all
copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
SOFTWARE.

```

### ISC

```text
ISC License

Copyright (c) See the per-package copyright above and the upstream LICENSE file.

Permission to use, copy, modify, and/or distribute this software for any
purpose with or without fee is hereby granted, provided that the above
copyright notice and this permission notice appear in all copies.

THE SOFTWARE IS PROVIDED "AS IS" AND THE AUTHOR DISCLAIMS ALL WARRANTIES
WITH REGARD TO THIS SOFTWARE INCLUDING ALL IMPLIED WARRANTIES OF
MERCHANTABILITY AND FITNESS. IN NO EVENT SHALL THE AUTHOR BE LIABLE FOR
ANY SPECIAL, DIRECT, INDIRECT, OR CONSEQUENTIAL DAMAGES OR ANY DAMAGES
WHATSOEVER RESULTING FROM LOSS OF USE, DATA OR PROFITS, WHETHER IN AN
ACTION OF CONTRACT, NEGLIGENCE OR OTHER TORTIOUS ACTION, ARISING OUT OF
OR IN CONNECTION WITH THE USE OR PERFORMANCE OF THIS SOFTWARE.

```

The runtime bundle’s licenses are MIT (17 packages) and ISC (`@lucide/vue`).
No GPL/Apache/BSD/MPL package is in the runtime bundle.  The Sunshine web UI
itself is GPL-3.0-only; the AIO `licenses/GPL-3.0.txt`, `NOTICE.md`, and
`docs/FILE-LICENSES.md` cover the upstream web UI/source.  The Debian/runtime
package license texts remain in the image at `/usr/share/doc/<pkg>/copyright`
and `/usr/share/common-licenses/`, and in the AIO `licenses/` directory.

## Build tooling (not in the runtime bundle)

| Package | Version | License |
|---|---|---|
| `@codecov/vite-plugin` | 2.0.1 | MIT |
| `@vitejs/plugin-vue` | 6.1.1 | MIT |
| `@vitest/coverage-v8` | 5.1.2 | MIT |
| `@vue/test-utils` | 2.6.0 | MIT |
| `jsdom` | 31.3.0 | MIT |
| `serve` | 14.2.8 | MIT |
| `vite` | 8.4.2 | MIT |
| `vitest` | 5.1.2 | MIT |

These are root `devDependencies` used by Vite/vitest/the Vue plugin for the
build; they are not shipped in `build/assets/web`.  Their exact versions are
pinned by `package-lock.json`.

## Verification / minimal fix

- The previous `_AIO-NOTICE.md` listed only the nine direct dependencies and did
  not enumerate the 18 bundled packages (including transitive @intlify, @popperjs,
  and @vue/* packages).  This audit adds the missing attributions/license/source
  rows.  The runtime web layer carries this file and the updated `_AIO-NOTICE.md`;
  the web manifest is regenerated.  This is the minimal lawful notice layer;
  no web behavior/server/auth/binary changes.
- Verify with `web-asset-preflight.sh <dist>` (default manifest verify) and the
  build manifest check; the manifest covers every file except itself.

