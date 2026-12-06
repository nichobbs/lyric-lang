# 2026-12-13: MSIL via-TIR lowers the host views of a map, nullable references with `??` and slice builtins with pending operands (D1149, D1160)

docs/70 phase 4c, part 8, slice 5.

- D1149: `dictGetKeys` and `dictGetValues` (the host's key and value views the standard library's `mapKeys` and `mapValues` iterate) are lowered in place with `MDictOp(DoGetKeys)` and `MDictOp(DoGetValues)`. Fixture `scripts/ci/msil-via-tir/mapviews.l`.
- D1160: a nullable reference is its reference (`String?`), `CvLiftNullable` of a reference is the operand, `a ?? b` over one is `dup; brtrue; pop; b`; the slice builtins copy with `Array.Copy` and so lower with operands on the evaluation stack. Fixtures `scripts/ci/msil-via-tir/coalesce.l` and `slicepending.l`.

Census (libraries plus the compiler and standard library closure) after D1148: 17634 of 18804 functions lower from TIR. The 1170 that do not are 507 AST-middle-end copies of generics (`isNone__String`, no TIR body: dead once the AST middle end's monomorphiser is off), 257 body-less `@externTarget` stubs, and about 400 others: `buffer[T]` and `array[N, T]` (the AST path's List-backed form, about 70), generic `@externTarget` calls over closed generic host types (`ConcurrentDictionary`, `Monitor`: about 40), async methods of `impl` blocks (8), the `for` of a value-type pattern, `NativePtr[Byte]` (22, native-only externs), an or-pattern that binds (4) and nullable scalars.
- D1161: a pattern that binds the `Unit` payload of a generic case (`Ok(u)` over `Result[Unit, E]`) binds nothing and a read of a `Unit` local emits nothing. Fixture `scripts/ci/msil-via-tir/unitpayload.l`.
- D1162: `NativePtr[T]` is a `native int`, `nativeNullPtr()` is zero and pointers compare by address. Fixture `scripts/ci/msil-via-tir/nativeptr.l`.
