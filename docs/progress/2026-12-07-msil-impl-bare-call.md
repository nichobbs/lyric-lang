# MSIL via-TIR: a bare sibling call inside an `impl` member lowers from TIR

docs/70 phase 4c, part 10, slice 8.

- The callee of an `impl` member of the unit is registered with the parameters the AST lowering recorded (`methodParamTypes` `#<i>`), not with the key's arity less the receiver: the key lists the receiver only where the member writes `self`, and an `impl` member usually leaves it implicit, so the callee was registered one parameter short and a bare sibling call (`echo(s)`, the receiver implicit) fell back with `a call with defaulted or omitted arguments` (the 3c part 11 repro; 5 functions of `msil-b`). The fallback reason now reports the argument and parameter counts. Fixture `scripts/ci/msil-via-tir/impl_bare_call.l`.
