# JVM on TIR: erased instances of free generics, and instances the AST path made no copy of (docs/70 phase 4b part 19, D1360)

A member of a generic type is one erased member of its class, and the free generics it calls had no instance under the JVM policy: `Tir.Mono` left `ident[T]` generic at the owner's parameter and tainted the caller, so `Box.echo`, `Box.twice` and the generic members of the compiler self-tests stayed on the AST path ("a call of a generic function"). With `MCtx.erasedArgInstances` (JVM policy only) the call has an instance at `param(Pkg::Box,0)`, and `Jvm.TirLower.tirOnlyFunctions` emits it from the typed IR as `__erased_<head>`; a call resolves to it from the instance's own signature (`erasedInstanceCallee`). The same emission covers a closed instance the AST path never made a copy of (a call in the operand of `?`, an instance of another package's generic), which is the family "a call of a function the code generator does not know" for free generics. Decision: D1360.

Census, before and after:

- `scripts/ci/jvm-via-tir/erasedinst.l`: 1 of 7 functions from TIR before, 8 of 11 after (the 3 left are the AST path's dead specialised copies, `no TIR body`); output identical to the AST build.
- `generic_member_calls_self_test`: the `ident` and `pair` fallbacks of `Box.echo`, `Box.twice` and `Other.echo` are gone (24 of 27, the rest `no TIR body`); `generic_member_calls_std_self_test` and `generic_member_stdlib_native_self_test` lose the `Std.Core::mapOption` fallback; `propagate_ctor_operand_self_test` lowers 80 of 80 (four `pass[String]` fallbacks before).
- Still open in the family: the members of an `impl` that have type parameters of their own (`$impl(Echo)::id(Label,V)`, `$impl(Mapper)::map(R,U)`), one function in each of `generic_interface_self_test` and `interface_method_generic_self_test`; #9916 stays open for them, and `strictTolerated` keeps both reasons until the census of main shows none.

Also folded in (D1361): a floating range is keyed by `doubleToBits`, the interface writer refuses a floating bound below format 12, and `floatrangepanic.l` pins the `Float` range panic.

D1362 (#9919): the zero value of an enum is its first case, so `array[N, Mode]` and a record with an enum field are written out under the JVM policy; `arrayzeros.l` is 1 of 1 from TIR (0 of 1 before) and `fixed_array_self_test` 61 of 61. Still open in #9919: arrays longer than 256 elements or wider than the 4096-node budget, and element types with no `zeroExpr`.

D1367 (#9916): the instances of a generic `impl` member are not overloads of it for the callee lookup, so `l.id(8)` on `impl Echo for Label { func id[V](...) }` lowers; `implgenericmember.l` is 3 of 3 from TIR (2 of 3 before), and `generic_interface_self_test` (49 of 49) and `interface_method_generic_self_test` (24 of 24) lose their last "a call of a function the code generator does not know".
