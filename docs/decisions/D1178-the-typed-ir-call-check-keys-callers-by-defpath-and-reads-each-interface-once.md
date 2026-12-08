# D1178: the typed-IR call check keys callers by DefPath, indexes each interface once and merges per file (docs/70 phase 6b follow-ups)

**Status:** accepted; implemented. Extends D1185. No behaviour change for a package of one file with no overloads.

## Decision

1. `callerLevels` (the level of each function of the file, read by `crossPackageDiagnostics`) is keyed by the function's DefPath key (`callerKeyOf`, as `Lyric.Resolve` names a function or a `Type.member` method), not by its simple name. Two overloads of one name keep their own level, so a `@proof_required` overload is judged and a runtime-checked one of the same name is not.
2. `crossPackageDiagnostics` indexes an interface's declarations by DefPath key once, when it first decodes the interface, instead of scanning every declaration for each call.
3. The typed-IR V0002 of a call the mode check's name-based pass already refused is dropped by position, now the file as well as the line and column (`mergeCallDiagnostics`): two files of a package can have a call at one line and column.
4. Tests in `verifier_iface_self_test.l`: a call through an interface method of a runtime-checked package is refused, an unreadable interface is W0043 and its callee is not judged, two overloads are keyed apart, `callerKeyOf` agrees with the resolver, and a position match in another file is not a duplicate.
