# D1369: JVM strict mode no longer tolerates "a call of a generic function" or "a call of a function the code generator does not know" (docs/70 phase 4b part 19, #9916)

**Status:** accepted; implemented. Extends D1308 (the tolerated set) and follows D1360, D1367 and D1368.

## Decision

`strictTolerated` loses its two #9916 entries. A function that stays on the AST path because a call of a generic function, or of a function the code generator does not know, cannot be lowered is `J0010` again. The families they covered are lowered: the calls of free generics from the members of generic types (D1360), instances the AST path made no copy of (D1368) and the generic members of `impl`s (D1367). The entry for #9919 narrows to what is left of it, "a zero value of array[": the zero value of an array longer than 256 elements or wider than the 4096-node budget of `Tir.Mono` (D1359), which needs a loop lowering of the element zero (`zerobound.l` pins it); the tolerated reasons now are `no TIR body`, that one and #9933 (#9921 left in D1372).

## Verification

Every fixture of `scripts/ci/jvm-via-tir/` builds under the default strict mode except `zerobound.l`, whose fallbacks are the tolerated #9919 reasons; `generic_member_calls`, `generic_member_calls_std`, `generic_member_stdlib_native`, `generic_interface`, `interface_method_generic`, `propagate_ctor_operand` and `fixed_array` pass on the JVM with the entries removed, and `lyric-conformance` passes on the JVM.
