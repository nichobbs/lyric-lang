# Checker: a record's fields are read once (docs/70 phase 5b part 4, D1401, #10003)

A package restored once for each of its packages from one assembly has each record in the symbol table twice, and `fieldsOfRecord` read every matching declaration, so the carried record entries had doubled fields (`(model, model)`) and Tir.Mono's verifier reported `construct-arity` (M0007) on the instances of `CpSess.Session::start` and `CpSess.Host::instance`. It reads the first declaration now. The verifier's message names the entry's fields. Unit case in `typechecker_self_test.l`.
