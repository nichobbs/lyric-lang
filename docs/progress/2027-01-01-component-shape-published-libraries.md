# A wasm32 component can consume a published library

`lyric build --target native --triple wasm32-wasi --shape component` links a registry library's satellite, lowering its
`@wasmImport` host imports, `promise` and `npm:` ones included, to WIT imports, and naming its types in export
signatures (D1719). `native-satellite-wasm-e2e.sh` runs the component under wasmtime and, with host imports, under jco
in both profiles. `B0086` now applies to `--shape plugin` only.
