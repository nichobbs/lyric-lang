# D1047: native on-demand instance bodies lower from TIR, and a by-value record `==` is synthesised field by field

Status: accepted (docs/70 phase 4a, #8613; #9370 item 3; follows D1046).

## Decision

**Instance bodies.** A generic function of another package that a TIR caller reaches was instantiated by the AST path's `ensureFnInst` (D533 item 6), so the instance's body was lowered from the AST even though the monomorphised TIR holds it. `instantiateTirFnInst` now lowers the instance's own TIR body first, under the name `ensureFnInst` would give it (`instIrName` of the package, the function, its arity and the argument layouts), through `instantiateTirBody`; both register in `fnInstCache` under that name, so an AST call site of the same instance reuses whichever was made first. A body that does not lower leaves the AST copy to be made, as before. The AST path's generic instantiation can go when the AST path does.

**By-value record equality.** After monomorphisation `same[T](a, b) = a == b` at a by-value generic record with a `Float` field (`Box[Double]`) is a plain `IoEq` on the instance (a `Float` is not a plain compare, D172, so `Tir.Mono` leaves it): the lowering reported `an operator on #N`. Native owns this: the TIR is the specified `==`, and the JVM and MSIL backends already compare a record by their own rules, so a second field-wise function in mono would be a second source of truth for `Float` equality. The two values are spilled to stack slots and compared by the code generator's synthesised `i1 __value.eq.<type>(i8*, i8*)` (scan kind `valueEq`), which is `emitValueEqN`'s rule: a `Float` equal when `==` holds or both are `NaN`, a `String` by content, a nested record, array or union by its own rule.

## Consequences

Fewer functions on the AST path in a bundle with generic cross-package calls; `Box[Double] == Box[Double]` through a type parameter lowers from TIR with the AST path's answers.
