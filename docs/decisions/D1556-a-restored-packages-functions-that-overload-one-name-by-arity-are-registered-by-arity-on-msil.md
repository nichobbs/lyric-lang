# D1556: the MSIL consumer registers a restored package's functions by name and arity (docs/70 phase 5b, #10273)

**Status:** accepted; implemented.

## Decision

`registerRestoredFunc` (`lyric-compiler/msil/codegen.l`) registers each exported function of a restored package under `<pkg>.<name>/<arity>`, as the registration of the build's own and the standard library's functions does, and keeps `<pkg>.<name>` as a first-wins alias. Its MemberRef signature key, return type, parameter-hint types and real parameter types (`restoredFuncParamTypes`) are recorded under both keys. `topLevelCalleeMsil` takes the arity registration of a restored function when it exists. The linkage entry of the function is already found by package, name and arity (D1552), so each overload binds to its own MemberRef.

Before, the first overload registered won and a call of another arity failed with `I0004` ("a call of a function the code generator does not know"). Two overloads of one name and one arity (told apart by parameter types only) still share one registration, as they do for the build's own functions.

## Verification

`scripts/ci/linkage-restored-e2e.sh` (both targets): the library declares `pad(String)` and `pad(String, Int)`; the interface's tables carry both entries and the application calls each.
