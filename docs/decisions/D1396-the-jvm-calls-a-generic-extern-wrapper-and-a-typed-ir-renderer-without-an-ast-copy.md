# D1396: the JVM calls a generic extern wrapper and a typed-IR structural renderer without an AST copy (docs/70 phase 4b part 20)

**Status:** accepted; implemented. D1304 stage 3 for two shapes, the two prerequisites D1395 named for making `LYRIC_JVM_SKIP_AST_MONO` the default (#10007).

## Problem

With the AST monomorphiser skipped, two shapes still needed an AST copy that no longer exists:

1. `val envOverlay = newConcurrentMap[String, String]()` in `Std.EnvironmentHost`: a module value whose initialiser calls an instance of a generic `@externTarget` wrapper (`<init>` of `ConcurrentHashMap`). `Tir.Mono` makes an instance with no body, `closedInstanceFallback` refuses an instance with no body to emit ("a host function"), so the typed IR's lowering failed and the AST initialiser failed on the missing `newConcurrentMap` copy (J002).
2. A call of `__lyric_str_<type>(value, depth)`, the structural renderer the typed IR synthesises for a generic type (`structtostring_generic`): the function has no AST copy and no instance name, so `calleeFor` found nothing (J0010).

## Decision

1. **An instance of a generic `@externTarget` wrapper is a call of the generic's own wrapper** (`hostInstanceCallee`, `TirLowerEnv.hostInstances`): the generic is declared once and emitted as one erased method of its package's class, so every instance calls that method, whose signature is already the erased one.
2. **A typed-IR structural renderer is a demanded function of the calling unit** (`isShowHelper`): it is treated like a closed instance (`bodiedInstances`, `closedInstanceFallback`, emitted by `tirOnlyFunctions` into the unit's class when a call demands it), restricted to the unit's own package.
3. **A module value's initialiser that stays on the AST path now says why** (`TirCensus.valFallbacks`, printed by the `LYRIC_JVM_VIA_TIR_TRACE=1` census as `fallback val <name>: <reason>`): the reviewer's request for visibility of `tirModuleValInit` fallbacks, not a strict violation.
4. `KNOWN_BLOCKED` in `scripts/ci/jvm-skip-ast-mono-e2e.sh` is empty: all 160 fixtures of `scripts/ci/jvm-via-tir/` build with the switch and print what the default build prints. #10007's condition 1 is met; conditions 2 (the JVM self-test and ecosystem suites with the switch on) and 3 (D1125) remain.

## Not decided

Making the switch the default and deleting the variable (#10007), and deleting the AST lowering (D1125).
