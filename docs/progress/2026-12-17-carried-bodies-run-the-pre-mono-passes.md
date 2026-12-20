# A restored generic's carried body runs the `?`, `ULong` and loop-invariant passes (D1494)

`pipeCarriedProvider` handed `Tir.Mono` a carried body that had only had its contracts elaborated, while a package's own functions are propagate-, unsigned- and loops-lowered first, so a restored generic with `?` reached the MSIL lowering as `XPropagate` and was refused with `I0004` under strict mode. The three passes now run on the carried body (`lowerPropagateCarried`, `lowerUnsignedCarried`, `lowerLoopsCarried`); `restored-dependency-codegen-e2e.sh` gains a `passes` case.
