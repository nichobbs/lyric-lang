# The native TIR lowering lays out foreign records and buffer arguments (docs/70 phase 4a, D905)

## What shipped

- A `foreign record` whose fields are plain is registered with a TIR layout; only one with a callback-typed field stays on the AST path.
- `NativePtr[R]` of a by-value record, the `NativePtr` to `NativePtr` conversion, and `buffer[T]` as an argument of a generic instance (`Result[buffer[Int], String]`) lower from TIR.
- `scripts/ci/gpu-examples-e2e.sh` passes with the TIR lowering on (compute, triangle, quad and layers, golden images identical on lavapipe); the one fallback left in those examples is the callback-field record.
- A conversion fallback names the kind and the two types.
