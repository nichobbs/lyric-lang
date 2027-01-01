# A wasm32 module can consume a published library

`lyric build --target native --triple wasm32-wasi --shape module` links a registry library's satellite, its host
imports (`@wasmImport`, `npm:` included) reach the glue and `.d.ts`, and its `[npm]` rows install with the project's
own (D1718, `B0087`). `native-satellite-wasm-e2e.sh` builds and runs a module under node in both profiles, against the
prebuilt standard library and the browser-host kernel fallback. `lyric publish` now packs a native-only package without requiring a `.dll`.
The `component` shape is still `B0086` (#10640).
