# D1625: The JVM backend reads call signatures from the typed IR (#8894)

**Status:** accepted; implemented.

## Context

D1615, D1623 and D1624 built the JVM's classes from the typed IR's type declarations. The cross-package call registry (`JvmFuncSig` entries, which the typed-IR lowering links calls through) was still filled from AST `TypeExpr`s of the parsed files, before the middle end, and then patched by six further passes over the middle end's output (derived, woven, shape-specialised, per-value and monomorphised names, and unannotated module values, the last by a second type-check of the package).

## Decision

- Parameter types, results and value types in the registry come from the typed IR: `TPackage.funcs`, `externFuncs`, `vals`, `wires` and `impls` for the packages of the build, `Lyric.Iface.typeDeclsOfIface` for restored ones, and the type declarations for distinct types and for a member with no body of its own (an `impl` member takes the interface member's declaration at the `impl`'s arguments). `jvm/codegen/08_sigs.l` maps them, sharing the header mapping.
- The registry is built twice. The first pass runs before the middle end, as before, and holds placeholders of the right arity: only its keys and owners are read, by the call-reachability walk. After every package's typed IR exists, the registry code generation links through is built once: the parsed files in the same order (so the first registration of a key still wins), then each compiled file as the middle end left it, which adds the synthesised names.
- The six patch passes, `registerMonoMemberSigsJvm`, `registerCheckedModuleVals` and `pipeCheckedModuleVals` are deleted: a module value's type is in the typed IR, and the other names are in the compiled files the second pass registers.
- A function the compiler synthesises into the source after the typed IR is built (`__lyric_range_`, `__lyric_str_`, `__lyric_cov_` with no typed declaration) and a C callback trampoline (`__lyric_cbt_`) keep a placeholder: nothing lowered from the typed IR calls them.
- A signature the typed IR does not declare is `J031`, an instantiation that fails is `J032`.

## Consequences

The host type behind `NativePtr` is spelled with its arity suffix, which the header mapping did not strip, so a signature over it would have named a class instead of the `long` address. The mapping strips it. (A `NativePtr` record field is refused by N0100, so no header was affected.) The alias and extern-name maps and `typeExprToJvm*` still serve code generation and are removed next.
