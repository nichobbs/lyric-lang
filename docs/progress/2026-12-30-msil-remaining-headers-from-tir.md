# MSIL headers of added declarations and the async pre-seed (#8894)

Fourth part of docs/70 phase 4 for the MSIL declaration headers (D1642).
Functions the lowering adds, module values, `config` fields, wires, external
`impl` validation and the async pre-seed are typed from the typed IR's
declarations. A missing header declaration is now the diagnostic `I0037`, and a
dependency declaration that did not convert says why.

Still typed from the AST: `@externTarget` stub types (whose AST and typed forms
differ by `object` erasure, D1442), the type arguments of `impl` interfaces and
the alias maps.
