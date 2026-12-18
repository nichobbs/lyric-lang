# Formatter keeps same-line comments on call arguments, list elements and binary operators (#2280); #8250 pinned

A multi-line call, list, tuple or binary expression moved a same-line `//`
comment onto the next line (`1, // one` became `1,` then `// one`, and a comment
after the last element moved past the closing bracket). `exprCallMulti`,
`exprListMulti` and `exprBinopMulti` now weave the trivia through
`appendTriviaInto`, which re-attaches a same-line comment to the previous
line. `fmt_self_test.l` covers all three.

#8250 (an open type argument fixed only by a pattern binding) was fixed by #8622
and D1381; the no-fix variant is T0224 on every target.
`testdata/reject/unpinned_pattern_bound_no_fix` pins it, and
`open_alias_self_test.l` already runs the fixed variant.
