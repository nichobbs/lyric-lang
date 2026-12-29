# D1653: a proof applies no callee of another file or package over a record with `var` fields

Date: 2026-12-29
Refs: #10383, #8616 (docs/70 10.3)

Amends D1630, D1631 and D1632. `lyric prove` keeps a record's field values across a call, so a callee that
writes a `var` field would leave the caller proving a stale value. A sibling-file callee whose signature
names a type that has or holds a `var` field is therefore not applied, and an imported package's record with
a `var` field is not modelled: such a call is V0033. The same gap for callees in the proved file itself
predates these entries and is tracked separately.
