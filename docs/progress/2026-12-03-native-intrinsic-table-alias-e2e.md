# Native: one collection-intrinsic table; alias type arguments pinned (D1046)

Docs/70 phase 4a, #9370 items 4 and 5. `tirCollectionIntrinsic` replaces two copies of the by-name collection functions, and `native-via-tir/aliasinst.l` pins that alias-spelled type arguments lower from TIR with the AST path's output.
