# D901 - `Tir.Mono` instantiates an impl's generic method for each call through the interface, and exposes the table

**Status:** accepted, implemented in `Lyric.Tir.Mono` (docs/70 phase 3c, §7.2; groundwork for the native vtable of an interface method with type parameters of its own, N0007, docs/70 phase 4a)

## Decision

1. **A call through an interface method at closed type arguments is noted.** `mCallee` keeps the arguments of `Callee.Interface`; `noteIfaceCallee` records each `(interface instance, method, closed typeArgs)` once. A call whose arguments are still parameters, or that names an uninstantiated generic interface, is not noted.
2. **Each impl of that interface instance gets the member instantiated.** `instantiateIfaceMethods` runs inside the `instantiateImpls` fixpoint: for every noted call and every impl block the pass produced for the same interface instance (a block with no parameters, or an instance of a generic one), the impl's member of the method's name is instantiated at the impl's arguments followed by the call's (`instFn`, as a direct call of an impl member is, D514). It runs to a fixpoint because an instantiated impl method body can contain a call at new closed arguments, and a generic impl can be instantiated after a call was met. Each `(call, impl)` pair is done once.
3. **The result is a table.** `MonoResult.implMethodInsts` has one `ImplMethodInst { iface, method, typeArgs, key, target, fn }` per pair: `fn` is the instantiated member, `target` the impl's target type, `key` the canonical text of `typeArgs` (`tyKeys`). A row exists for every implementor of the interface instance, not only for targets that reach the call, so a backend that builds one vtable per constructed target can fill every slot. A default body is a member of each impl (`Lyric.ImplDefaults` copies it, D860 item 4), so it has a row like any member; a default called on a receiver whose impl is in another package than the interface is #9428.

## Effect

`tir_mono_self_test.l` covers the rows of a two-implementor interface at one argument list and the fixpoint (a call inside an instantiated impl method adds the rows for its own arguments). 4a part 11 builds the native vtable and dispatch on the table.
