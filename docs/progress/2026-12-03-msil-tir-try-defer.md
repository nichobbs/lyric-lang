# MSIL via-TIR lowers try/catch/finally, defer and scope (D1078, D1079)

`Msil.TirLower` (docs/70 phase 4c part 3) lowers `try`/`catch`/`finally` (statement and value forms), `defer` and handle-less `scope` from TIR. `return`, `break` and `continue` inside a protected region `leave` (through a function epilogue for `return`), as the AST path does. Fixtures `scripts/ci/msil-via-tir/trycatch.l` and `defer.l` run both ways in `msil-via-tir-e2e.sh`. Async, `await` inside `defer` (#9502) and `spawn` are next. See D1078, D1079 and docs/70 §13 phase 4c.
