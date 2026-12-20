# D1482 — The MSIL typed-IR lowering checks an inline range over `UInt`, `ULong` and `Byte` with the type's own ordering

**Status:** shipped

Strict mode refused every function with a parameter, local or result of a refined unsigned type (`Lyric.UnsignedProof.upper`: "a parameter of type ULong range -9223372036854775808 ..= -1"). The bounds in that text are not a defect: the typed IR keeps the bounds of a range as `Long`s, so the `ULong` range `9223372036854775808u64 ..= 18446744073709551615u64` is the bit patterns `Long.MinValue ..= -1`.

**Decision.** `msilTyOf` and the range guards accept a refined `UInt`, `ULong` and `Byte`, as they did a refined `Int`, `Long`, `Double` and `Float`. A `UInt` and a `ULong` range compare unsigned (`clt.un`, `cgt.un`), the `UInt` bounds are pushed as their 32-bit pattern, and a literal in range is recognised by comparing the same way (the sign bit of a `ULong` flipped); a `Byte` is the canonical 0..255 `Int` and compares signed. The violation text prints a `ULong` bound as the unsigned decimal it is.

**The AST lowering is wrong here.** Its check of a `UInt` parameter compares signed, so a value inside `UInt range 3000000000 ..= 4000000000` panics. The fixture therefore runs only through the typed IR (`check_spec_only`), as the JVM's `unsignedhigh.l` does.

**Tests.** `msil-via-tir/unsigned_range.l` in `msil-via-tir-e2e.sh`: a `UInt` and a `ULong` range at the top of the type, a checked `val`, and a value below the range that panics.
