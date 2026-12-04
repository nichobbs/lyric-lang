# Native: protected impl members and async generic instances named from TIR (D1048)

Docs/70 phase 4a (#8613). A protected type's `impl` member resolves through the bare-name signature, and a call of an async generic instance resolves to its AST copy through `asyncFns`; the callers lower from TIR instead of staying on the AST path.
