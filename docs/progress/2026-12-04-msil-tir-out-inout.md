# MSIL lowers `out` and `inout` parameters and arguments from TIR (D978)

Docs/70 phase 4c, part 4, slice 4. `lyric build --target dotnet --via-tir` lowers a function with `out` or `inout` parameters (a managed pointer read with `ldind` and written with `stind`) and a call that passes a local, a parameter or a record field by address (`ldloca`, `ldarga`, `ldflda`). `out`/`inout` receivers, list or array elements and globals stay on the AST path with their reason. `scripts/ci/msil-via-tir/outparams.l` runs both ways in `msil-via-tir-e2e.sh`. See D978 and docs/70 section 13, phase 4c.
