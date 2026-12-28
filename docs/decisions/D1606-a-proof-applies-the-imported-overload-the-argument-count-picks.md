# D1606: a proof applies the imported overload the argument count picks

Date: 2026-12-28
Refs: #10383, #8616 (docs/70 10.3)

`lyric prove` left out every overloaded name of a dependency, so a call of one with a `requires:` was
always V0033. It now lists all of a package's public functions and applies the rule it already applies
to the proved file's own overloads (#8341): a call reaches a declaration only when that one alone takes
its arguments by count. An overload the verifier cannot read (an unsupported type, `inout`, `out`) blocks
the calls it might take, so those still fail closed. Overloads that differ only by parameter type stay
unresolved. A postcondition is assumed for a name only if it may be assumed for every overload of it.
