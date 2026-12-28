# D1621: native function, slot and wrapper signatures come from typed declarations (#8894 slice 3)

**Status:** accepted; partly implemented.

## Context

D1620 moved the native backend's non-generic layouts to the typed IR. Function headers, interface slots and
protected wrappers still typed themselves from AST `TypeExpr`s.

## Decision

- A lowered function takes its parameter and result types from the lowering of its typed declaration. The comparison
  against a second, AST-derived header is removed: the typed IR is the only source.
- A stub's header, `main`'s result type and module-value types come from the typed declarations.
- Non-generic interface slots and protected wrappers take their types from `TTypeDecl` members, and a member an
  `impl` gives a protected type (#7457) from that member's typed function. `CodegenUnit` carries the package's typed
  functions and `impl` blocks as written, before monomorphisation.
- A position that writes `Self` keeps the written type: a slot erases a bare `Self`, and the resolved type does not
  say where `Self` was written.
- A prebuilt library has no typed functions, and its interface has no function declaration for an `impl` member.
  Its headers are typed from the declarations synthesised from the interface, which spell resolved types.
- The emitted LLVM IR is unchanged.

## Still on the AST, with the native alias pass until then

Generic instantiation and by-value classification (which need type arguments as `Ty`), generic interfaces and `impl`
targets.
