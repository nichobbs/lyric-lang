# D909: a native function left on the AST path is an error in native CI

Status: accepted (docs/70 phase 4a, part 13; the first slice of the flip, section 13).

## Decision

With the fallback inventory of #8613 empty (every native example, the graphics, window, text, game and UI scripts, `Std.Parallel` and `native-web` lower with zero TIR fallbacks), the TIR lowering is no longer a best-effort path with a safety net, so a fallback is a regression.

- `scripts/ci/native-fallback-report.sh`, the wrapper every native CI job uses, is **strict by default**: a `fallback:` line in the build output fails the job. `LYRIC_TIR_FALLBACK_STRICT=0` reports without failing, for investigating a new fallback.
- `scripts/ci/native-via-tir-census.sh` applies the same rule to each native self-test it builds.
- **The one exempt reason is `String.normalize`/`isNormalized`**, refused on native on purpose (docs/01 marks them dotnet and JVM only; tests pin the error, #7304, #7452), matched by its name (`builtin String.normalize`) and nothing else.
- **The one known fallback** is `Box::into[Int]` in `inout_receiver_self_test.l`: a generic instance the AST path names by its own spelling. It is listed by name in the census script and is deleted with the AST path (suite migration and deletion are the next slices).
