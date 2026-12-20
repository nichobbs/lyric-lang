# The JVM TIR seam does not count the AST-only helpers (D1006)

The checker's `__lyric_str_N` renderers, `__lyric_cov_N` conversions and the elaborator's `__lyric_range_N` checkers are appended after the TIR is built and have no TIR body by design, so `Jvm.TirLower.tirTryFunction` no longer counts them as fallbacks (the native seam did the same in D1002). `LYRIC_JVM_VIA_TIR_TRACE=1` lists every function kept on the AST path with its reason.
