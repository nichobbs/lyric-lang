# 2026-12-07: MSIL census: AST specialisation copies with a Tir.Mono instance (D1234)

The `no TIR body` group of the MSIL via-TIR census is now split: `no TIR body, AST specialisation copies: C of N have a Tir.Mono instance of the same generic`, with an `uncovered copy:` line for each copy that has none. 4c part 11 uses it to make strict mode skip the copies.
