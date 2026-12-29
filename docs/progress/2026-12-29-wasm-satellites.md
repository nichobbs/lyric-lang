# Published native libraries on wasm32-wasip1 (docs/76 N-P4, #10476)

`lyric publish` builds a `wasm32-wasip1` satellite with the others, and `lyric build --target native --triple
wasm32-wasi` of an executable links the restored satellite. The `module` and `component` shapes still refuse published
libraries. CI publishes, restores, links and runs a consumer under wasmtime (`native-satellite-wasm-e2e.sh`).
