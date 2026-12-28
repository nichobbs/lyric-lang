# Native: the AST-copy matching and write-only call registries are deleted (#8896)

- Native binds every call through the typed IR's `SymbolId`s. The code that
  named instances after AST monomorphiser copies, and the registries nothing
  read, are gone (D1612).
