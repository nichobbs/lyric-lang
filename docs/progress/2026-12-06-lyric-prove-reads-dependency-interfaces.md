# 2026-12-06: `lyric prove` reads the interfaces of restored dependencies (docs/70 phase 6b, D1183)

Shipped: a proof of a project file applies the contracts of the dependencies it imports, read from their package interfaces (a .NET assembly's `Lyric.Interface.<Pkg>` resources, a JAR's `META-INF/lyric/<Pkg>.lyri` entries). Through the CLI, against a library built to an assembly: a discharged precondition is proved, a call that breaks the precondition fails at the call, an unproven callee's postcondition is not assumed by a `@proof_required` caller, a runtime-checked callee's function is V0002 and its `@axiom` function is callable. `scripts/ci/prove-imported-interface.sh` runs it in the proof step of `ci.yml`.

Not yet: recording `Proven` (verifier version and goal hash) in an interface when a library is proved; calls through a value.
