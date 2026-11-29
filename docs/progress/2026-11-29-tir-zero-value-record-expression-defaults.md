# TIR zero value of records with expression field defaults (docs/70 phase 3c, D902)

## What shipped

- `PackageBuild.fieldDefaults`: the built, converted default of each field of a non-generic record, passed through propagate, unsigned, loops and contracts.
- `Lyric.Tir.Mono.zeroExpr` builds `T.default()` at such a record as a construction from them (the native census: `lyric-ws` `Ws.Kernel.Net` `RegistryMeta`, `ConnState`, `RateEntry`).
- `tir_mono_self_test.l`: the non-literal default case now pins the construction; a mixed-defaults case added.
