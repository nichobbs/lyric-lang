# D1608: a proof applies imported contracts over `inout` and `out` parameters

Date: 2026-12-28
Refs: #10383, #8616 (docs/70 10.3)

`lyric prove` admitted an imported or sibling-file function only with `in` parameters. The verifier already
models `out` and `inout` arguments for the proved file's own functions (#8102), so those contracts are now
applied too: the precondition is a goal and the argument takes a new value at the call. A body that writes a
parameter is never unfolded, only its contract is used. A `Unit` result is still not admitted.
