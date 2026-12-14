# MSIL: the census of strict mode for every package (docs/70 phase 4c part 19, D1403)

Strict mode for every package was measured, not enabled: the libraries and examples are clean, but the compiler's own self-tests and the fixture packages they build refuse shapes the typed-IR lowering does not cover (about a fifth of the self-tests). The default stays the toolchain's packages (D1317); `LYRIC_MSIL_TIR_STRICT=1` asks for every package. The backlog is #10043 to #10050. A compound assignment to a `Map` element now lowers from the typed IR (`map_compound.l`).
