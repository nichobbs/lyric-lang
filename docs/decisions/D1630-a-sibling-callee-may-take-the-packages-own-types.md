# D1630: a proof applies a sibling-file callee over the package's own types

Date: 2026-12-28
Refs: #10383, #8616 (docs/70 10.3)

`lyric prove` applies the contract of a function in another file of the package whose signature names a
record, opaque type, union, enum or distinct type that the package declares: the name means the same
declaration in both files. A signature naming any other type, or an imported package's callee naming any
type of its own, is still refused, and a call of one with a `requires:` is V0033.
