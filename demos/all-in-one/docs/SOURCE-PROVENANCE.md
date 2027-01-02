# Source provenance — fixed image generation / public recipe

## Fixed-image generation commit

- Commit: `06656537117d63ae9dc202836cb1bd80c9b71d40`
- Fixed image: `localhost/libvirtualinput-aio:fixed-8293814597`
  ID `a0ac7d49c3023fa498b26a0f4917072ea1fc124a14f63f07a03e50ae547da37d`,
  manifest digest `sha256:a7371793a56f1d93a8a81f8c469f16d4d6ca0a169b172c0ae0e58b9c9e5474f6`,
  38 layers, runtime 462/467, main 432 / MWS 78 / optional 30.

## 26 local COPY files and the three reverts

The Containerfile's local COPY/ADD sources are 26 files: 19 file sources plus
the 7 files under `apps/desktop/t7g`.  The two `--from=mws` sources are named
stage inputs, not build-context files.

Three files differed from the fixed-image generation commit and were reverted
to that commit's bytes:

| Path | SHA-256 after revert |
|---|---|
| `launcher/quickstart-pair.py` | `79f4b3863aa7ad64ba96117ef7f275468a703ecf358c73d57fc4c57b847efdd0` |
| `launcher/stack-unified.sh` | `a1391386ef263d47ad70d68b9d3874405d7df53897b7f4b2ea818bd1b7e116d5` |
| `launcher/session-unified.sh` | `b1004e814335b302cf4387de274ed2852685b1ea94a6d3ce8b37186a119cc68a` |

The other two diffs were the old internal default paths
(`/tmp/wlhome/xdg`, `/tmp/wlhome`) versus the AIO runtime's
`/tmp/aio-runtime` and `/data/home`.  The AIO PID1 exports
`XDG_RUNTIME_DIR=/tmp/aio-runtime` and the real AIO runtime uses that path;
the public commands/README use `/tmp/aio-runtime`.  The source file defaults
are the fixed-image generation values, so the source matches the image.

## Verification (26/26)

Parse the Containerfile's local COPY/ADD sources (skip `--from=mws` stage
inputs), expand `apps/desktop/t7g` to its 7 files, and compare each source
SHA-256 with the corresponding path in the fixed image:

```sh
podman run --rm --user 0 --entrypoint sha256sum \
  localhost/libvirtualinput-aio:fixed-8293814597 <image-path>
```

Result: `local_copy_file_count 26`, `MISMATCH_COUNT 0`,
`ALL_26_IMAGE_SHA_MATCH`.  This is the source/image correspondence check; it
does not rebuild or modify the fixed image.

## Containerfile / label provenance

- The only build-relevant difference between the public recipe and the fixed
  image generation recipe is the intentional
  `org.opencontainers.image.source` value: the public repository URL instead
  of the original private source URL.  All runtime COPY bodies are identical.
- Other Containerfile text is documentation/comments, not build inputs.  If a
  build-time source ever differs from the fixed image, the real image hash is
  canonical and the corresponding source/record is updated here.  In this
  tree, all 26 local COPY sources match the fixed image.
- The fixed image config/diffIDs are not modified or rebuilt.  The package is
  a push/copy of the fixed image.
