# Bundled `formatN` from TIR; injective equality instance names (docs/70 phase 3c, D900, D889)

## What shipped

- `Lyric.LlvmBridge.bundledTirOf`: a bundled package that calls `formatN` is checked with `Std.String` visible, so the builder writes the `Std.String.formatArgs` call (D885) and native lowers it from TIR (D900). `native-via-tir-census.sh` fails if a format built-in is left in TIR.
- `Lyric.Tir.Mono`: the name of a generic record instance's equality function ends with the instance's symbol id, so two instances cannot share a name; `tir_mono_self_test.l` covers distinct names and the instances that keep `IoEq`.
