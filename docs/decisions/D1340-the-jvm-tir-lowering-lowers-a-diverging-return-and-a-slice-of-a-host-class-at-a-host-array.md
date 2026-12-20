# D1340: the JVM TIR lowering lowers a diverging return value and a slice of a host class at a host array (docs/70 phase 4b part 18)

**Status:** accepted; implemented. Extends D1339 and #9921.

## Problem

- `return match n { case 0 -> { return 1 } ... }`, the body `@derive(Hash)` writes for a union, has type `Never` (every arm returns), and `requireSameTy` refused it against the function's `Int` (`a return value whose type is not the destination's: Never for Int`).
- A `slice[JCallback]` handed to the method of an `impl` of an extern interface is an `Object[]`, the descriptor wants `Callback[]`. `adaptTo` copied an `Object[]` into a typed array for a primitive element only (`an argument whose representation is not the destination's: [Ljava/lang/Object; for [Ljavax/...Callback;`).

## Decision

- A `return` of a `Never` value is lowered as the value followed by the unreachable marker; no result is emitted and no type is compared.
- An `Object[]` where an array of a class other than `Object` is wanted is copied element by element with the element class's cast, through the same helper (`emitUnboxHostArray`) the primitive case uses.
- The diagnostics of the two reasons name both types, so a census states the cases left in #9921.

## Verification

`scripts/ci/jvm-via-tir/returnmatch.l` (a derived `Hash` on a union and a hand-written `return match`) and `slicehostclass.l`, output identical to the AST path's. `map_key_self_test.l` and `iface_dispatch_jvm_self_test.l` lose their fallbacks.
