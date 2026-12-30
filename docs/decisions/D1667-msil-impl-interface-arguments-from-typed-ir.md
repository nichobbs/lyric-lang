# D1667: MSIL takes `impl` interface type arguments from `TImplDecl` (#8894)

**Status:** accepted; implemented. Follows D1642 and D1643.

## Context

The dotnet backend converted the `TypeExpr`s of an `impl`'s interface arguments itself, for external interfaces (the TypeSpec the class implements and the conformance check) and for in-bundle ones. `TImplDecl.ifaceArgs` already carries the same types, but `buildImplDecls` left out a block with no members.

## Decision

- `buildImplDecls` records every `impl` block it can type, members or not.
- The backend finds the block's `TImplDecl` by its source span (including the file) and types the arguments over the class type parameters of the target (`implVarsOfTarget`, shared with member signatures).
- A block with arguments and no typed declaration is the internal error `I0037`.
