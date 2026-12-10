# D1317: MSIL TIR strict mode is on by default for the toolchain's own packages, with an explicit tolerated set (docs/70 phase 4c, part 17, slice 4)

**Status:** accepted; implemented. Extends D1207 (opt-in strict mode, `I0004`); mirrors the JVM's D1124 and D1304 stage 1.

## Context

D1207 made a function the TIR lowering refuses an error under `LYRIC_MSIL_TIR_STRICT=1`, off by default, and deferred the flip until the census was empty apart from the functions the TIR has no body for. After D1314 to D1316 the census of the shipped artifacts is: the ecosystem libraries only `no TIR body`; the standard library bundle (`lyric.full.toml`) and the compiler closure a handful of host-kernel shapes. The census of the dotnet test corpus (the `msil-tir-census` artifacts) still has about a hundred single-construct reasons, each pinned by a test of that construct (refined `Long` and `Double`, `Nat`, restored generic records' members and carried instances of restored generics (docs/70 phase 5), the structural `==` on collections, ...), so a default that refused every refusal would break working programs (docs/70's native lesson: the AST path is the specification until it is deleted).

## Decision

- Strict mode is on by default for **the toolchain's own packages**: those named `Std.*`, `Lyric.*`, `Msil.*` and `Jvm.*`, except test packages (a name containing `SelfTest` or `.Tests`, or ending in `Tests`). `LYRIC_MSIL_TIR_STRICT=0` turns it off and `=1` turns it on for every package. A package outside the toolchain keeps the AST fallback until the census of the whole corpus is clean.
- A fallback under strict mode is `I0004` unless `TirLower.strictTolerated` names its reason. The tolerated reasons are `no TIR body` (the AST specialisation copies and their stubs, until the function list is the TIR's, D1304 stage 3) and the host-kernel shapes of the standard library that have no MSIL type yet: an extern stub whose TIR types differ from the AST lowering's or that names a type with none (`ValueTask`, host arrays, bracket-suffixed extern aliases), a lambda for a typed host delegate, a slice of host classes, a `Func` the host types by its own parameters, a C callback userdata slot, `==` on a host `List`, and the `internal` accessors of `Std.Tls` a per-package build of a sibling kernel cannot see.
- Each tolerated family, and each family the corpus census still has in user packages, is listed in #9923 with the work that retires it; a family leaves the list in the change that lowers it, and the default extends to the rest of the corpus when the list is empty.

- The deferred review suggestion of part 16 is folded in: `CodegenCtx.tirAsyncTaken` is a map, so the test of a lifted lambda's owner is a lookup.

## Verification

`msil-via-tir-e2e.sh`: the same program under a `Lyric.` package name is refused with `I0004` naming `copiedCount`, builds with `LYRIC_MSIL_TIR_STRICT=0`, and builds as before under a package of its own. The compiler and standard library closure and the standard library bundle build with strict mode on.
