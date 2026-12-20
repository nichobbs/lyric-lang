# 2026-12-06: a `?` in a `defer` or `finally` body is T0234 (D1190)

Closes #9725 on the owner's answer: the type checker rejects a postfix `?` inside a `defer` or `finally` body (T0234, the code D1092 gave `return`), instead of the invalid IL dotnet used to emit through the propagate lowering. A `?` in a lambda declared in the block is allowed, as a lambda's `return` is. Three reject-corpus cases, four typechecker self-test cases, docs/01 4.3, the book's control-flow chapter and appendix B. No source in the repository used one.
