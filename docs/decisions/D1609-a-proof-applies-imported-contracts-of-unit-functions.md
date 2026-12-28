# D1609: a proof applies imported contracts of `Unit` functions

Date: 2026-12-28
Refs: #10383, #8616 (docs/70 10.3)

`lyric prove` refused (V0033) every imported or sibling-file function with a `Unit` result and a
`requires:`. A `Unit` result carries no value, so such a call is now applied like any other: its
precondition is a goal and its `out`/`inout` arguments take new values. A function with no written result
type, declared in another file of the package, is still refused.
