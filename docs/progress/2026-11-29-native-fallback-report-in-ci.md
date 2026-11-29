# Native CI reports the functions that stay on the AST path (docs/70 phase 4a, D898)

## What shipped

- `scripts/ci/native-fallback-report.sh`: runs a native CI script with the TIR census on and ends with the distinct fallback reasons (job summary too); `LYRIC_TIR_FALLBACK_STRICT=1` turns a fallback into an error.
- The graphics, window, text, draw, game, UI, accessibility and `Std.Parallel` steps of `native-platforms.yml` and the web smoke step of `ci.yml` run through it.
