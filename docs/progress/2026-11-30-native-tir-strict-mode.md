# Native CI treats a TIR fallback as an error (docs/70 phase 4a, D909)

## What shipped

- `native-fallback-report.sh` is strict by default; every native example, graphics, window, text, game, UI and `native-web` job fails when a function stays on the AST path. `LYRIC_TIR_FALLBACK_STRICT=0` restores report-only.
- `native-via-tir-census.sh` fails on a fallback in any native self-test it builds.
- Exempt by name: `String.normalize` (documented refusal). Known: `Box::into[Int]`, until the AST path is deleted.
- Next: migrate the suites that call `codegenNativePackage`, then delete the native AST path.
