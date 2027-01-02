# Sunshine web build inputs / reproduction (candidate 8297956028)

This directory carries the exact root build manifests used to produce the
`build/assets/web` dist for the Sunshine management-web fix candidate.

- Source: `LizardByte/Sunshine` (same tree as `SunshineStream/Sunshine`) at
  commit `30662b32a06664afcef4a06b81cb0cbc7593e9d7`.
- Build inputs: `package.json` and `package-lock.json` copied from the pinned
  upstream root (SHA-256 values are in `../web/web-THIRD-PARTY-NOTICES.md`).
- The web sources are `src_assets/common/assets/web`; `vite.config.js` builds
  them to `build/assets/web` (base `./`, Vite 8.4.2).
- Toolchain used: Node v20.19.2 / npm 9.2.0.  Node may emit EBADENGINE
  warnings for the pinned engines; the build succeeds.  Use the upstream
  specified Node/npm line (or a compatible Node 20/22) and the locked
  package-lock for reproduction.
- Build commands (from the upstream source root, with these manifests):
  ```sh
  npm ci --no-audit --no-fund
  npm run build
  ```
  Output: `build/assets/web/` (dist + metadata, including
  `sunshine-esm-stats.json`).  Copy the contents of `build/assets/web/`
  into the AIO web layer (`/opt/sunshine-patched/assets/web/`).
- The `package.json` declares GPL-3.0-only (Sunshine web UI); the bundled
  npm packages retain their own licenses.  See
  `../web/web-THIRD-PARTY-NOTICES.md` for the 18 runtime bundle packages,
  build-tooling list, MIT/ISC texts, and source/lock hashes.
- No server/auth/CSRF/browser or binary/libvirtualinput change is made by
  this build input.
