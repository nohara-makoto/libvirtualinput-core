# demos/all-in-one — standard AIO (canonical demo entry)

This directory is the canonical public demo source/recipe for the standard
all-in-one AIO (Core + Sunshine/Moonlight/MWS + desktop/apps).  It contains the
clean public AIO source/recipe and the management-web fix recipe under
`fix-web/` (candidate local/pending Dot confirmation; not a new public package).

- One-line launch / quickstart: see the clean AIO README/REPRO in this directory
  and the public AIO repository
  (https://github.com/nohara-makoto/libvirtualinput-aio-demo).  The fixed public
  OCI package is
  `ghcr.io/nohara-makoto/libvirtualinput-aio-demo@sha256:d93b4c94...`.
- The fix recipe builds a candidate from the fixed base with the complete
  upstream-standard Sunshine web dist (pin 30662b32...); see `fix-web/README.md`.
  The candidate is not published; old digest/tag untouched.
- This tree is the canonical entry; the public AIO repository remains the clean
  AIO source/compatibility tree.  Private data/logs/secrets are not included.
