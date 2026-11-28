# FallingNotes

## ALWAYS BUILD AFTERWARDS

After ANY code change, ALWAYS run `./build.sh` before finishing, so `FallingNotes.app` is rebuilt and up to date.
Plain `swift build` is not enough: it does not update the `.app` the user opens. Run `./build.sh` before committing
or pushing, and report whether it succeeded.

## Working on the renderer and exporter

- The look is defined once, in `buildScene` (Renderer.swift). Never draw in a backend; add an op or change the scene.
  After any change there, run `FallingNotes.app/Contents/MacOS/FallingNotes --check-renderers "<a .mid file>"`.
- Bump `SegmentCache.renderRevision` whenever frames or encoder settings change, or old cached pieces get reused.
- Encoder settings were chosen by measuring quality (PSNR/SSIM and flat-block "banding" counts against a near-lossless
  reference), size and time. Re-measure before changing them; the hardware encoder at quality 1.0 breaks, at 0.8 it bands.
- No dead code or experiment switches left behind: remove scaffolding when an experiment ends.
- Delete temporary exports and test files when done (and the segment cache in ~/Library/Caches/FallingNotes).
