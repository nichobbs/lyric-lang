# MSIL: hidden exports from the function list (docs/70 phase 4c part 17, D1345)

The MSIL code generator decides `[LyricHidden]` from `Lyric.Pipeline.pipeFunctionList` (through `TirUnitInput.hiddenFns`) instead of the AST rule, and reports a disagreement between the two as a census fallback. First consumer of the list (D1304 stage 3); the JVM's follows.
