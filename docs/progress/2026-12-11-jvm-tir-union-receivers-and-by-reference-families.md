# JVM on TIR: union receivers, protected types over a type and a value, spawn cells, generic field places and String? concatenation (docs/70 phase 4b part 18, D1339)

Five of the tolerated families of D1308 lower from TIR (#9917, #9918, and the `String?` operand of #9921); `strictTolerated` loses `a receiver of `, `an out or inout argument that is a field of a generic or unknown record`, `a captured out or inout parameter`, `a local captured by reference that has no cell` and `a String operator with an operand of type String?` (a receiver of a restored package's type that has no layout stays tolerated as part of #9933).

Census before (push run of main, JVM self-tests): `generic_interface` 3 receivers of `Shape`, `value_generic_protected` 1, `protected_byref` and `generic_member_calls` 1 each, `nested_lambda_var_capture` 1, `tls_server_jvm_tests` 1. After: none of these; `generic_interface` and `generic_member_calls` keep only the calls of generic functions of #9916.
