# D1369: JVM strict mode no longer tolerates "a call of a generic function" or "a call of a function the code generator does not know" (docs/70 phase 4b part 19, #9916)

**Status:** accepted; implemented. Extends D1308 (the tolerated set) and follows D1360, D1367 and D1368.

## Decision

`strictTolerated` loses its two #9916 entries. A function that stays on the AST path because a call of a generic function, or of a function the code generator does not know, cannot be lowered is `J0010` again. The families they covered are lowered: the calls of free generics from the members of generic types (D1360), instances the AST path made no copy of (D1368) and the generic members of `impl`s (D1367). With D1370 (the oversized zero array) the #9919 entry goes too, and with D1372 (#9921) the tolerated reasons are `no TIR body` and #9933's ", which has no layout".

## One more lookup

Removing the entries exposed a call of a method of another package overloaded by parameter count (`Rd.Lib::Ov::m(Ov,Int,Int)` called from an instance of a generic that the application's unit holds, `restored_default_args_self_test`'s generic-overload project). The calling unit does not know the other package's method names (`dupMethods` is its own), so `calleeFor` found the wrong overload under the plain name; it now also tries the registry's per-count name `Owner#name/<count>` (D1261). That is what keeps the project building under strict mode.

## Verification

Every fixture of `scripts/ci/jvm-via-tir/` (157) builds under the default strict mode; `generic_member_calls`, `generic_member_calls_std`, `generic_member_stdlib_native`, `generic_interface`, `interface_method_generic`, `propagate_ctor_operand` and `fixed_array` pass on the JVM with the entries removed, and `lyric-conformance` passes on the JVM. The census of the push run of this change is the final check: a reason that remains is `J0010` there.
