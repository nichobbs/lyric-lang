# MSIL on TIR: an async state machine that needs more fields than Pass 1 predicted lowers on a second pass (docs/70 phase 4c part 32, D1490)

A state machine the typed IR lowers with more fields than the AST pre-scan predicted is no longer an `I0004` under strict mode: the pass records the exact count, the bridge reruns the build with it as the prediction (at most three passes) and the function lowers from the typed IR. Pinned by `scripts/ci/msil-via-tir/async_fields_exceed.l`; `lyric-search`'s `msAwaitTask` (34 fields against 19) is the case that found it.
