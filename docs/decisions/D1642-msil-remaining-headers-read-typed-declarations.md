# D1642: MSIL headers of added declarations, config, wires and the async pre-seed are typed from the typed declarations (#8894)

**Status:** accepted; implemented. Follows D1640 and D1641.

## Context

After D1641 the MSIL backend still converted AST types for: the functions the lowering adds (module value initialisers, C callback trampolines, P/Invoke methods), module values and constants, `config` fields, wire bindings, the validation of external `impl` members, and the pre-seed of signatures the async scan reads.

## Decision

- A function the lowering adds takes the signature of the declaration it was made from: an initialiser returns the value's type, a trampoline has the C signature of its `extern func` callback parameter (`synthesisedFnSig`).
- Module values, constants, `config` fields and wire members are typed from `TPackage.vals`, `configs` and `wires`; external `impl` members are validated against the same member signatures their headers use.
- The async pre-seed reads typed signatures. A function with no typed declaration seeds nothing, since the pre-seed is a hint. Generic dependency functions are recorded apart from non-generic ones, which may share a name and parameter count.
- A header with no typed declaration is the internal error `I0037`; a dependency declaration that did not convert adds the reason.
