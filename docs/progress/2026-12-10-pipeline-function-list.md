# `Lyric.Pipeline.pipeFunctionList`: the functions a backend emits, from the typed IR (docs/70 phase 4c part 17, D1331)

The walk D1304 stage 3 asks for: per package, the `TFnDecl`s in declaration order with their DefPath key, owner kind (top level, type member, impl member), owner parameter count and the hidden, instance, carried and TIR-only flags, then the instances `Tir.Mono` placed in the package. Backend-neutral; no backend consumes it yet. Pinned by `tir_mono_self_test.l`.
