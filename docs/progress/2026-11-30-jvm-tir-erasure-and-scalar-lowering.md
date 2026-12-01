# The JVM backend starts lowering TIR: the erasure pass and scalar functions (docs/70 phase 4b, D930 to D932)

- **Plan (D930).** `Jvm.TirLower` lowers a `TFnDecl` to the AST lowering's `LFunc`, per function, behind `--via-tir`; the native census, fallback report, default flip and strict mode (D520, D859, D898, D909) are the template, then the AST lowering and its inference are deleted.
- **Erasure pass (D931).** `Lyric.Tir.Erase` marks every crossing of an erased slot with `XConvert(CvErase)` (a value written) or `XConvert(CvUnerase)` (a value read), keeping the type on both sides; the verifier checks the types agree; `pipeEraseTir` runs it after `Tir.Mono`. Covered by `tir_erase_self_test.l`.
- **Slice 1 (D932).** Scalar functions (arithmetic, comparisons, `if`, `match` on scalars, `while`, `loop`, `for` over ranges, direct calls) are lowered from TIR with `lyric build --target jvm --via-tir`; the rest stay on the AST path and are counted with their reason. `scripts/ci/jvm-via-tir-e2e.sh` runs both builds under `java` and requires equal output.
- **Slice 2 (D933).** `String` values: literals, `+`, interpolation, comparison, `length`, `match` on literals, `toString` of `Int`/`Long`/`Bool`/`Char`, `println` and `print`.
- **Slice 3 (D934).** Records of the unit: construction, field reads, `.copy`, assignment to `var` fields, through the code generator's field layouts; `CvErase`/`CvUnerase` are lowered.
- **Slice 4 (D935).** Unions of the unit: case construction, `match` with case patterns, bindings and guards, erased generic payloads unerased from the declaration.
- **Slice 5 (D936).** Symbols of dependencies: keys through the shared interner, unions of other packages (`Option`, `Result`), functions of other packages by the registry.
- **Slice 6 (D937).** `?`, the `ULong` conversions and loop invariants run as TIR passes before lowering; record patterns and destructuring `val`.
- **Slice 7 (D938).** `panic`, `try`/`catch` (without `finally`), `throw`, `var` without an initializer, and per-statement line markers.
- **Slice 8 (D939).** `requires:`/`ensures:` as asserts from `Tir.Contracts`; the `assert` builtin.
- **Slice 9 (D940).** `UInt`/`ULong` arithmetic and comparison, module-level `val`s, and the unreachable tail after an all-returning `if`.
- **Slice 10 (D941).** Integer overflow panics (D163) for `Int`, `Long`, `UInt`, `ULong`, with the AST path's messages; found by sweeping the JVM self-tests with the TIR path on.
- **Slice 11 (D942).** `async func` as the synchronous methods the JVM has, `await` of a call, records of other packages.
- **Fallback report (D943).** `scripts/ci/jvm-fallback-report.sh`, the JVM form of D898: report-only until the inventory is empty.
- **Slice 12 (D944).** Enums of the unit: case values, `==`/`!=`, case patterns; and the JVM fallback sweep (control-flow and contract miscompiles fixed: code after a return is not emitted).
