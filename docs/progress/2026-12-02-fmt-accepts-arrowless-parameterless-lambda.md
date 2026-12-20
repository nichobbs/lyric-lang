# `lyric fmt` formats a parameterless lambda written without an arrow (D1004, #9622)

`val bump = { n = n + 1 }` made `lyric fmt --write` refuse with "formatting would change the code-token sequence". The formatter writes the canonical `{ -> n = n + 1 }`; the loss check now treats the `->` directly after a `{` as not part of the comparison, on both sides. Covered by `fmt_self_test.l`; formatting the `jvm-via-tir/closures.l` fixture in its arrowless spelling now succeeds.
