# FallingNotes

## ALWAYS BUILD AFTERWARDS

After ANY code change, ALWAYS run `./build.sh` before finishing, so `FallingNotes.app` is rebuilt and up to date.
Plain `swift build` is not enough: it does not update the `.app` the user opens. Run `./build.sh` before committing
or pushing, and report whether it succeeded.

## ALWAYS UPDATE THE VERSION NUMBER

The `VERSION` file is the app's version (shown in the sidebar footer and About window). Whenever the app has changed
since the version in `VERSION` was released (compare with the latest `v*` git tag / the last commit that touched
`VERSION`), bump it before finishing: patch (x.y.Z) for fixes, minor (x.Y.0) for new features. Do this together with the
build, and say which version you set. Don't wait to be asked.

## ASK BEFORE RELEASING

Always ask the user to authorize a version release before publishing one: building the release DMG, tagging, and
`gh release create`. Pushing to `main` is fine without asking (commit and push straight to `main`, no feature branches),
but a release only happens after the user explicitly says to ship it.

## Working on the renderer and exporter

- The look is defined once, in `buildScene` (Renderer.swift). Never draw in a backend; add an op or change the scene.
  After any change there, run `FallingNotes.app/Contents/MacOS/FallingNotes --check-renderers "<a .mid file>"`.
- Bump `SegmentCache.renderRevision` whenever frames or encoder settings change, or old cached pieces get reused.
- Encoder settings were chosen by measuring quality (PSNR/SSIM and flat-block "banding" counts against a near-lossless
  reference), size and time. Re-measure before changing them; the hardware encoder at quality 1.0 breaks, at 0.8 it bands.
- No dead code or experiment switches left behind: remove scaffolding when an experiment ends.
- Delete temporary exports and test files when done (and the segment cache in ~/Library/Caches/FallingNotes).
