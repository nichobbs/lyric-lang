# An extern collection argument with other type arguments is rejected (docs/70 phase 3c, D1003, #9623)

`lyric build` accepted `take(m)` for `take(m: in Map[String, String])` with `m: Map[String, Int]` (and the same for `List`), because the extern-type assignability fallback compared only the host class. It now compares the declaration first: the same declaration at other type arguments is T0043. Covered by two reject-corpus cases.
