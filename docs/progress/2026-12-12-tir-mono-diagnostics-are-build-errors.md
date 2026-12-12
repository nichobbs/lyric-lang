# The diagnostics of Tir.Mono are build errors on every backend (docs/70 phase 4b part 20, D1387)

`MonoResult.diags` was read only by the census. `Lyric.Pipeline.pipeMonoDiagnostics` / `pipeGateMonoDiags` turn it into errors, and the JVM, MSIL and native bridges stop the build on them right after monomorphising (JVM: `jvmBundleTirUnits(monoDiagsOut)`; MSIL: `MsilTirBundle.monoDiags`; native: `monoTirInputs(monoDiagsOut)`). `MonoDiag.span` and `addDiagAt` let a diagnostic name the call that demanded an instance. M0009 stays retired (D393). Unit test: `tir_mono_self_test.l`.
