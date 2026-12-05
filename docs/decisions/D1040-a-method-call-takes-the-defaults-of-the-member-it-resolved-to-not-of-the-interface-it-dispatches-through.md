# D1040 - A method call takes the defaults of the member it resolved to, not of the interface it dispatches through

**Status:** shipped

A call on the concrete type of an `impl` member (`Sq(s = 4).area()`) is built as a dispatch through the interface method (`viaImpl`, D1022), but the arguments the call leaves out are the resolved member's: `impl Shape for Sq { func area(self: in Sq, scale: in Int = 3) }` takes 3 even where `Shape.area` declares 2 (the checker warns T0161). `buildMethodCall` passed the interface method's symbol to `buildCallArgs`, so a default declared in another package was read from that package's interface under the interface method's key and the call took 2 (8 where the AST path gives 12; `jvm_cross_package_collision_self_test.l` test 19 with the JVM TIR path on). A default of the checked package was unaffected: it comes from the resolved parameter, which is the member's.

`buildCallArgs` now takes the symbol the call resolved to (`sym0`); the callee of the `XCall` is still the interface method. Pinned by the `impldefaults` project of `jvm-via-tir-e2e.sh` (two packages, AST and TIR outputs identical, `12` and `8`).
