# D967: the MSIL TIR lowering calls the functions of restored packages (docs/70 phase 4c)

Status: accepted; shipped. Slice 10 of the plan of D961.

## Decision

A function of a restored package is registered under its bare FQN (`<package>.<name>`, first overload wins), not under `<fqn>/<arity>` as the functions of the build and the standard library are, and its scalar parameters are recorded as `object` in `funcParamTypes` for the AST lowering's own argument coercions. The lookup of D963 (`externOf`) therefore tries `<fqn>/<arity>` first and the bare FQN second, and for a restored function takes the parameter types from `restoredFuncParamTypes`, which holds the declared ones. A registered signature whose parameter count is not the key's arity (an overload the bare key did not register) is not a callee of the lowering. The argument and result type checks of D962 apply unchanged, so an overload with other MSIL types is a fallback, never a mis-bound call.

## Verification

The compiler self-tests call restored compiler packages throughout: the dotnet self-test sweep with the switch on (196 files) passes with the same three failures as with it off or killed (D962), 66 percent of the functions of the sweep lower from TIR, and `make ilverify` reports 0 errors over 95 DLLs.
