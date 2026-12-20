# MSIL via-TIR refuses jumps out of finally and defer bodies (D1080)

`Msil.TirLower` now falls back, with a named reason, for a `return`, or a `break` or `continue` of a loop outside it, inside a `finally` or `defer` body, instead of emitting IL the CLR rejects (D1080, review of D1078). Loops wholly inside such a body still lower (`scripts/ci/msil-via-tir/finallyloops.l`).
