# D1175: the package interface carries the body of each exported generic function as typed TIR (docs/70 phase 5b, slice 4)

**Status:** accepted; implemented for exported generic functions. Extends D1171 and D1172; the split of the work is the coordinator's.

## Context

A generic function cannot be called across a package boundary except by specialising it in the consumer, so a restored package carries its body. Today the contract metadata carries it as source text (`ContractDecl.body`) and copies the private generic helpers it reaches under package-unique names (`generic_carry.l`, #8427). docs/70 §9.2 and §9.4 replace both with typed TIR in the interface.

## Decision

1. `IfDecl.body: Option[IfBody]` (format 10, extended in place: no format-10 artifact existed before it). `IfBody` is the body's `TExpr`, the position of each parameter (`paramLocals`, as `IfContracts`) and the declarations the body names (`entries`, as defaults carry them, D482).
2. The codec records every `TExpr` kind, statement, pattern and place (`iface_body.l`; tags 16 and up of `iface_expr.l`). Locals are slots: parameters `0 ..`, every other declared local the next number in the order the writer meets it, so the bytes do not depend on the builder's numbering. A reference to a declaration is its DefPath key, re-interned by the reader (the form types already use). Node ids are not recorded and spans are none: a decoded node has id 0 and the consumer numbers its copy. Contracts and `where` bounds stay in `IfContracts` and the type parameters; the body is the builder's output before contract elaboration.
3. The producer (`Lyric.Tir.Build.buildPackageBodies`) builds the body of each `pub` or `internal` generic function with its own package's tables. A body the codec cannot write is left out (the function then has none) rather than failing the interface; the census counts how many of the exported generics carry one.
4. `Lyric.Tir.Build.readCarriedBody` gives a consumer the function as a `TFnDecl` over its own symbols, with the declarations the body names.
5. `generic_carry.l` and the contract metadata's body text stay until `Tir.Mono` specialises from carried bodies (3c) and the backends emit hidden exports (4b, 4c). Nothing is deleted by this change.
6. Aspect, wire, config and scope content is not carried: no source-text section (re-parsed text is what docs/70 §9 replaces). The contract metadata stays their source until the weaver and `Lyric.WireExpand` consume TIR. How a wire or config template is carried is Q-TIR-006.

## Not yet

Hidden private helpers a body reaches, and the bodies of generic types' members; the per-backend hidden emission.
