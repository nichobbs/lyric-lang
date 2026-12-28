# Satellite constants are functions, so an older seed compiles the CLI

The documentation deploy on `main` failed after #10392: its cached stage-0 seed cannot resolve a qualified
cross-package `pub val`, so `Lyric.Satellites.satelliteTag` and the other constants were unknown names.
`Lyric.Satellites` now exposes them as functions.
