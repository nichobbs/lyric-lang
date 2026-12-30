# D1598: the front-end check appends synthesized helpers without rewriting their call sites (docs/70 phase 3c)

**Status:** accepted; implemented. Follows D1597 (#8613).

## Context

`pipeCheckFront` passed each stringified structured operand (D282) and each covariant value (D211) through its synthesized function on the AST. No backend lowers a body from that file: the typed IR, built by `pipeTirSource`, makes these calls. The backends do declare functions from the checked file's items, so the functions themselves must be in it. Removing both rewrites outright fails the compiler's own build with "a call of a function the code generator does not know".

## Decision

`pipeCheckFront` appends the render helpers and, where the target builds covariant instantiations, the conversion helpers (`addSynthesizedHelpers`), and leaves the call sites as written. `lowerShowSites` and `applyCovariantSites` remain for `pipeTirSource`.

Array lowering (`lowerArraySites`) stays: native codegen reads the record field defaults it writes.

Declaring the helpers from the typed IR, which would remove the items too, belongs to the backends' phase 4 work.
