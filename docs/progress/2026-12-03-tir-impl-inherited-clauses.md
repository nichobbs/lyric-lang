# Impl members assert their interface's inherited clauses on TIR (docs/70 phase 3c, D1032, D1033)

## What shipped

- The TIR builder builds the `requires:`/`ensures:` an `impl` member inherits from a same-file interface method; native (and any TIR consumer) now asserts them. Before, a function lowered from TIR dropped them.
- Interface method signature clauses are numbered by `renumberNodeIds` (they were all id 0).
- `ownerNameOf` names an `impl` member as the AST path does.
- Not covered: interfaces of another file or package (phase 5, restored interfaces), generic interfaces (stay on the AST path, counted).
