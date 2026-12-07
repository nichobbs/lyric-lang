# D1214: a JVM TIR instance at a `List`, `Map` or tuple type argument finds the AST lowering's specialisation (docs/70 phase 3c part 11, #9696)

**Status:** accepted; implemented. Extends D1022 and D1151.

## Context

#9696: `showIt[T]` at `List[Int]` or a tuple stayed on the AST path on the JVM, reported as "a call of a function the code generator does not know" with "no TIR body" for the instance. Both were name joins, not renderer gaps (the structural renderers are synthesised in the pipeline, D1093): the TIR spells a `List[T]` argument as its JVM class (`extern java.util.ArrayList`1[Int]`), which `astTypeKey` refused (a space), and `tirTopLevelFn` read the parameter list of `showIt[(Int,String)](T)` from the `(` of the tuple argument.

## Decision

`astTypeKey` maps `extern java.util.ArrayList`1[X]` to `List[X]` and `extern java.util.HashMap`2[K,V]` to `Map[K,V]` before mangling, so the instance name is the AST's (`showIt__List_Int`). `tirTopLevelFn` finds the parameter list at the first `(` outside `[...]`. Nothing is added to the renderers.

## Verification

`jvm-via-tir/structtostring_generic.l` now holds the native fixture's `List`, `Option` and tuple instances: 10 of 10 functions lower from TIR (7 of 10 before), with the AST path's output.
