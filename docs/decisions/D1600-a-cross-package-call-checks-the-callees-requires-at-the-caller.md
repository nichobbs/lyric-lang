# D1600: a cross-package call checks the callee's `requires:` at the caller (docs/70 §10.2)

Status: accepted; implemented between the packages of one build. The rest is tracked in #10393.

## Decision

1. Declaration expansion (`Lyric.CallsiteExpand`), after the weave so composed aspect contracts are included, gives each `pub` top-level function with `requires:` two private entry points: `__lyric_pre_<f>(args.., site)` (the clauses) and `__lyric_body_<f>(args..)` (the function without them). Expanding to source items before checking means no backend, interface or linkage change.
2. A direct call from another package of the bundle is rewritten on the typed IR (`Lyric.Tir.Callsite`, before `?` lowering) to bind its arguments once, call the check with the caller's site, and call the body. The function itself keeps its own check for other callers, so no precondition is evaluated twice.
3. The contract pass treats both entry points as public boundaries: a release build keeps their `requires:` as it keeps the function's, and invariant boundary checks still apply to the body.
4. The message is the clause as written plus `(called at <package>/<file>:<line>:<column>)`. The file is its name only, so build output does not depend on where the build ran. §10.2's example wording and declaration site are not used yet.
5. Panic messages built at run time exposed a native bug: `assert` released the message's temporaries on the path where they were never built. `lowerPanicCall` now scopes them to the panic path.

## Verification

`callsite_self_test.l`; `release-contracts-e2e.sh` (dotnet, jvm and native, debug and release).
