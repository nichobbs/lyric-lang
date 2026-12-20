# Native: on-demand instance bodies from TIR; by-value record `==` (D1047)

Docs/70 phase 4a, #9370 item 3. A cross-package generic instance lowers from its own TIR body (the AST copy is the fallback), and `==` on a by-value record the monomorphiser left as an `IoEq` (a `Float` field) compares field by field through a synthesised function.
