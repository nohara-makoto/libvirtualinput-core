# P13c FF_RUMBLE 自動E2E統合試験

実際のコンポーネントを接続した自動E2E試験 (詳細は
`docs/p13c-ff-e2e.md`)。

```text
ff_producer (evdev FF_RUMBLE, preload consumer)
  -> vinputd (仮想 Switch Pro / evdev + UHID)
  -> UHID_OUTPUT
  -> libvirtualhid 実 UHID バックエンド -> parser -> P13a 4成分API
  -> Sunshine P13b handle_output() (candidate) / 従来処理 (baseline)
  -> feedback queue (test-only ハーネスが観測)
```

## 実行

```bash
# 前提: libvirtualinput ビルド済み
#   build/libvinput-preload.so / target/debug/vinputd
bash tests/upstream/p13c/run.sh
```

run.sh は Sunshine baseline / candidate の両ツリーを独立ディレクトリに
構築し (固定 SHA 検証、P13a パッチ、candidate のみ P13b 製品パッチ、
両方に test-only パッチ)、シナリオごとに独立した vinputd
(独立ソケット) とハーネスを実行する。

## ファイル

- `run.sh` — baseline/candidate 構築と全シナリオ実行、証跡保存
- `ff_producer.c` — evdev FF_RUMBLE シナリオ生成器 (seq / seq_rl /
  single / asym / gain / erase / close / pulse / multi)
- `e2e_parser.py` — producer/result/raw ログの判定 (固定期待値)
- `run_e2e_parser_selftests.py` — 判定ロジックの自己試験
- `sunshine-p13c-testonly.patch` — Sunshine 向け test-only パッチ
  (E2E ハーネス gtest + RAW 観測フック。製品パッチとは分離)
- `results/` — 実行証跡 (summary、シナリオ別ログ、parser 判定)

## 到達レベル

- L1 (FF_RUMBLE -> UHID_OUTPUT): PASS
- L2 (実 UHID backend -> feedback queue): PASS
- L3 (Moonlight 通知シリアライズ実行): BLOCKED (セッション/暗号鍵が必要)
- L4 (実通信): BLOCKED / L5 (物理振動): 対象外

詳細と制約は `docs/p13c-ff-e2e.md` を参照。
