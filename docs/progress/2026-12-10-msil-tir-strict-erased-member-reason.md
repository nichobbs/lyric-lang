# MSIL on TIR: strict mode tolerates only the erased own-parameter member (docs/70 phase 4c part 17, D1332)

The fallback reason of an erased member with type parameters of its own is its own string, and `strictTolerated` names that one instead of every "a generic function". Pinned by `scripts/ci/msil-via-tir/own_params.l`.
