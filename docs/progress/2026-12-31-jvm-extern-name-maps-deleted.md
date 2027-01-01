# The JVM's extern-name maps are gone (#8894)

The JVM backend no longer builds or reads maps from written type names to Java classes (D1703). Calls on restored records' `impl` methods are covered by a new fixture, `scripts/ci/jvm-restored-impl`.

Remaining for #8894 on the JVM: the `BareFuncRef` use, the call registry's import-aware view and the alias rewrite calls (deleted with `Lyric.AliasRewriter`).
