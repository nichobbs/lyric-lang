# Front-end bug sweep, part 1 (#9390, #9602, #9603)

- **#9390.** A match arm whose body is an assignment (`case Some(v) -> x = v`, and the compound forms) parses as a one-statement block. Before, the parser read the arm body as an expression and reported `P0201` at the next token. `parser_self_test.l` pins it.
- **#9602.** The checker's `constructorSymbolOf` ignored a type alias, so `A(a = 1)` for `alias A = R` (and the package-qualified `App.Pg.TenantScope(...)`) had no construction callee and the typed-IR builder reported `I0002`. It follows the alias to the record it names. `tir_build_self_test.l` pins it.
- **#9603.** An extern property read whose host type is `System.String` is left unchecked by design (it may be null, and an `extern type` alias of it is Lyric's `String`), so `m + "-"` took the unchecked type of `m` and the next `+` in a chain had no type. `inferBinop` types `+` with a host-typed or unresolved left operand beside a `String` as `String`. `tir_build_self_test.l` pins it with a fake host property.
- Closed as already fixed: #9780 (add0e4b), #9377 (`lyric test a.l b.l` is a usage error, `cli-args-e2e.sh`), #10128 (D1475).
