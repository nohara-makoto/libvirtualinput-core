# C ABI 仕様 (v1)

ヘッダ: `include/virtualinput.h`。SPDX: MPL-2.0。ABI 版: 1。

## 型

| 型 | 説明 |
|---|---|
| `vi_context` | 接続コンテキスト (不透明)。 |
| `vi_device_id` | `uint32_t` のデバイス ID。 |
| `vi_options` | `struct_size`, `abi_version`(=1), `socket_path`, `flags`(v1:0), `timeout_ms`(0=既定)。 |
| `vi_event` | `{type, code, value}` (16 バイトワイヤと同形の下位)。 |
| `vi_abs_desc` | 絶対軸の `{code, min, max, fuzz, flat, resolution, initial}`。 |
| `vi_device_desc` | デバイス能力記述子 (kind, bustype/vendor/product/version, name, phys, uniq, keys/abs/rel/msc/props/ff/joy_buttons/joy_axes, ff_effects_max)。 |
| `vi_feedback` | `{struct_size, kind, device_id, strong, weak, seq}`。 |

## 関数

| 関数 | 返値 | 説明 |
|---|---|---|
| `vi_abi_version()` | `uint32_t` | ABI 版 (1)。 |
| `vi_connect(opts, out)` | 0 / 負 errno | デーモンへ接続。`opts=NULL` で既定 (環境変数 `VINPUT_SOCKET`)。 |
| `vi_create(ctx, desc, out)` | 0 / 負 errno | 動的デバイス生成 (gamepad/FF)。 |
| `vi_create_profile(ctx, name, out)` | 0 / 負 errno | 正準プロファイルから動的デバイス生成 (`xbox360-compatible-v1`)。 |
| `vi_submit(ctx, id, events, n)` | 0 / 負 errno | フレーム配送 (EV_KEY/EV_REL/EV_ABS/EV_MSC)。 |
| `vi_destroy(ctx, id)` | 0 / 負 errno | 動的デバイス破棄。 |
| `vi_get_poll_fd(ctx)` | fd / 負 errno | 通知 fd (borrowed)。v1 は `-ENOTSUP`。 |
| `vi_next_feedback(ctx, out, n)` | 個数 / 負 errno | FF feedback 取得。v1 は `-ENOTSUP`。 |
| `vi_disconnect(ctx)` | void | 切断・解放。 |

## エラー

- 返値は `0` (成功) または負の `errno`。
- 主な errno: `EINVAL`, `EPROTO`, `EACCES`, `ENOENT`, `EBUSY`, `ENOTSUP`, `ENOSPC`, `EAGAIN`, `EIO`。

## 互換性

- `struct_size` / `abi_version` で構造体の版を判定する。未知の ABI は `EPROTONOSUPPORT` 相当で拒否。
- 追加フィールドは末尾追加し、`struct_size` で前方/後方互換を保つ。
- 永続論理デバイス (P5) は C ABI を介さず IPC (`persist_*`) を直接使う。将来の C ABI 拡張は ADR を追加してから行う。