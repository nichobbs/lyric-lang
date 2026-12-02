# D983: `out` and `inout` arguments are lowered from TIR on the JVM, caller side (docs/70 phase 4b, slice 20)

Status: accepted; shipped. Slice 20 of the plan of D930; completes D982.

## Decision

A `TArgOut`/`TArgInout` argument is the reference to its place, an object implementing the parameter's `Lyric/Lyric$Ref$<K>`. The TIR lowering builds it by the place's kind:

- **A local** passed by reference lives in a heap cell for its whole life, so the callee's reference, the caller and any closure reach one location. A pre-pass over the function body (`byRefLocalsOf`, over `Lyric.Tir.Walk`) finds every local named as a by-reference place; its slot holds a one-element array (`LCtx.cells`, `slotTys` keeps the local's own type). Reads load element 0, assignments (compound ones too) store into it, and the declaration (`val`/`var`) allocates a fresh cell at each execution, as the AST path does. A parameter that is itself by reference is passed on as the reference it already is (the types agree, since TIR conversions are explicit). A local bound by a pattern or a loop that is also passed by reference falls back (`allocSlot` refuses it).
- **A field** `recv.f` is reached through its record: the reference object holds the receiver, evaluated at the argument's turn, so the order of evaluation is the order of the arguments (the AST path spills to temps for the same effect). Fields of generic records fall back.
- **A global** and **an element** passed by reference fall back (D179: the middle end has already turned the element into a local on the AST path; TIR keeps it a place).

The reference classes are synthesised by the TIR lowering itself (`placeRefClass`, `<package>$TirRef$<n>`, one per shape), without the conversions the AST lowering's classes make: a TIR value already has the parameter's type. They reach the package through the new `TirLowerEnv.emitted` (`TirEmitted`: classes, helpers, shape table), which the code generator drains into its closure list and used-helper list after each lowered function (`drainTirEmitted`). The same channel serves closures and the runtime helpers of later slices.

A `Byte` place, an array place and an `out`/`inout` receiver still fall back.

## Verification

`scripts/ci/jvm-via-tir/outparams.l` now covers a local in a cell, a local declared inside a loop, fields of a `ref record`, a by-reference parameter passed on, and the earlier callee cases; it lowers 9 of 9 functions and prints what the AST path prints. The JVM self-test sweep with the switch on and off gives identical pass counts.
