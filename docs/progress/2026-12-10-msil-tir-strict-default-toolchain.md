# MSIL on TIR: strict mode by default for the toolchain's own packages (docs/70 phase 4c part 17, D1317)

A function of a `Std.*`, `Lyric.*`, `Msil.*` or `Jvm.*` package (tests excepted) that the TIR lowering refuses is the build error `I0004` unless its reason is in the tolerated set (`no TIR body` and the host-kernel shapes the standard library still has). `LYRIC_MSIL_TIR_STRICT=0` turns it off, `=1` turns it on for every package. Other packages keep the AST fallback until the corpus census is clean. Pinned by `msil-via-tir-e2e.sh`.
