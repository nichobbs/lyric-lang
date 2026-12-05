# The `astonly` JVM via-TIR fixture is a lowered fixture (D1006, D1034)

#9665 made the checker's structural `toString` renderers typed functions in the TIR, so `main` of `scripts/ci/jvm-via-tir/astonly.l` no longer falls back and the fallback-counting check of #9651 failed on main. `astonly` is now a `check_fixture` (every function lowered, output as the AST path's) with the guard that a renderer is not counted as `no TIR body`; the `LYRIC_JVM_VIA_TIR_TRACE=1` check that the census names its fallback function runs on `collfallbacks.l`, which still has one.
