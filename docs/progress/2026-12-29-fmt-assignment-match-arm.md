# `lyric fmt` accepts assignment match-arm bodies (#10424)

`case p -> x = v` is parsed as a one-statement block carrying the statement's span (#9390). The formatter wrapped it in
braces, so the loss guard refused any file with such an arm. It now renders the bare statement, as it already did for
`return`, `throw`, `try`, `break` and `continue` arms; a braced arm keeps its braces. `fmt_self_test.l` covers both.
