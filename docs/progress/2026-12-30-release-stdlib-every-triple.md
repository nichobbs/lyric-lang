# Releases ship the prebuilt native stdlib for every supported triple

Every release archive carries `lib/native-std/` for all six supported triples, and a wasm32-wasi build links the
wasm32 set instead of compiling the standard library (docs/76 §7, D1583). `native-stdlib-all-triples-e2e.sh` checks
the sets are built on each host CI covers; `native-stdlib-wasm32-e2e.sh` links every package of the wasm32 set and
runs it under wasmtime.
