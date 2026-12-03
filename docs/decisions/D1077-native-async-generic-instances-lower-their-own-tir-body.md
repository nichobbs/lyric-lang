# D1077: native async generic instances lower their own TIR body

Status: accepted (docs/70 phase 4a, #8613; #9370 item 3; follows D1048 and D1047).

## Decision

D1048 let a TIR call of an async generic instance (`firstGenericAwait[Int]`) resolve to its AST copy's IR name through `asyncFns`, but left the copy as the body, so the instance's declaration was never paired with it and the census reported `firstGenericAwait__Int: no TIR body`. An async instance now registers its declaration in `instFns` beside its name, as a synchronous instance does (D1047), and the TIR lowering produces the coroutine exactly as it does for a non-generic `async func`: the instance's own TIR body replaces the AST copy.

## Consequences

The last async census entry of `hoisted_literal_shape_self_test.l` clears. The AST path's generic instantiation of async functions is dead once the AST path is deleted.
