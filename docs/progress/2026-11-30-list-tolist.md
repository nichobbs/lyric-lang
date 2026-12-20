# `List[T].toList()` builds and runs on every target (docs/70 phase 3c, D918)

## What shipped

- The checker types `List[T].toList()` as a `List[T]` and records the built-in `List.toList`; MSIL, the JVM and the native TIR lowering copy the elements (#9541). It no longer stops the build with I0002, which unblocks deleting the native AST path's `toList`.
- `list_tolist_self_test.l` (dotnet and JVM) and the `listtolist.l` native fixture (AST path against TIR, and AddressSanitizer) pin copy contents and independence.
