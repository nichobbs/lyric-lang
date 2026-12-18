# T0231 for a module-level `val f = { x -> ... }` (#9312)

The unfixed-lambda-parameter check ran only for local bindings, so a module-level `val` with an unannotated lambda parameter reached the typed-IR builder (and the MSIL T0120 backstop) untyped. `checkDeclTypeRefs` now runs `reportUnfixedLambdaParams` for an unannotated module-level `val`. Record field defaults always have the field's declared type as the expected type, so they need no check. Reject case `module_lambda_param_unfixed`; docs/01 5.4 names module-level bindings.
