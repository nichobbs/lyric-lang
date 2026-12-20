# 2026-12-05: a `return` in a `defer` or `finally` body is T0234 (D1092)

Closes #9704 on the owner's answer: the type checker rejects a `return` inside a `defer` or `finally` body (T0234), instead of the invalid IL dotnet used to emit. Four reject-corpus cases, four typechecker self-test cases, docs/01 4.3, the book's control-flow chapter and appendix B. No source in the repository used one.
