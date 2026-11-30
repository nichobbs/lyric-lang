# The native TIR lowering constructs callback-field records and lowers carried private helpers (docs/70 phase 4a, D906)

## What shipped

- A `foreign record` with a callback-typed field is constructed from TIR (the trampoline address is stored as the layout's plain pointer).
- The private helpers a carried generic calls (`__priv_<Pkg>_<name>__copy`) are named in the call table and lowered from the original function's TIR; the instances unit carries every package's non-generic functions for it.
- The GPU, window, text, draw and game examples and `examples/native-web` lower every function from TIR; their e2e scripts pass with the TIR lowering on (golden images identical on lavapipe).
