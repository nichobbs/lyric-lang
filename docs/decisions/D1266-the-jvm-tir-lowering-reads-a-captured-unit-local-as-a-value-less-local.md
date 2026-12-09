# D1266 - The JVM TIR lowering reads a captured `Unit` local as a value-less local of the closure's body

**Status:** shipped

Extends D1055 (`Unit` locals have no slot) and D1193.

A lambda that captured a `Unit` local fell back with "a captured local with no slot" (a `Unit` parameter, which has a slot holding `null`, with "a captured Unit local"): the capture loop looked the local's slot up and refused one it did not find. A `Unit` local has no value to carry, and its initializer and assignments already run for their effects where it is declared. The capture is now recorded in the closure body's own `unitLocals` and the closure keeps no field or constructor argument for it, so the body reads it as it reads a `Unit` lambda parameter.

`scripts/ci/jvm-via-tir/unitcapture.l` (3 of 3 from TIR; `viaLambda` was a fallback) is run against the AST path's output. The trace and strict-mode checks of `jvm-via-tir-e2e.sh` that used it as their fallback example use `unitgeneric.l`'s `Id.apply` instead (D1193's erased generic method instance, which still stays on the AST path).
