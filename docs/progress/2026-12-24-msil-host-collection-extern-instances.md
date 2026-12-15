# 2026-12-24 - MSIL lowers generic extern instances over host List and Dictionary from the typed IR (docs/70 phase 4c part 26, D1449)

A generic `@externTarget` function over an extern alias of `List`1` or `Dictionary`2` (`ListOf[T]`) now has instances on the typed path: the closed host type is the one representation (D1449). Constructors of such a result build the closed type, and a named delegate parameter of a member of a concrete list closes the delegate with the list's element type. Under `LYRIC_MSIL_TIR_STRICT=1`, `typed_ffi_delegate_self_test` and `generic_extern_methodspec_self_test` pass.

Remaining in this family: `generic_extern_valuetype_instance_self_test` (a value-type generic host struct, `VT[T]`, has no MSIL type on the typed path).
