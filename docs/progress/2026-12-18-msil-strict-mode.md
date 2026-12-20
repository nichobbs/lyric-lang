# MSIL via-TIR strict mode (D1207)

docs/70 phase 4c, part 11, slice 5. `LYRIC_MSIL_TIR_STRICT=1` makes a function the TIR lowering refuses (other than the no-TIR-body families) the error `I0004` instead of an AST fallback. Census used to choose it: 2433 of 2457 functions of the compiler's self-tests lower and the rest are all `no TIR body`; 1059 of 1175 of fifteen ecosystem libraries lower, with about ten real gaps beyond the no-body families. Strict by default and the deletion of the AST lowering wait for `Tir.Mono.instancesByPackage` to drive emission.
