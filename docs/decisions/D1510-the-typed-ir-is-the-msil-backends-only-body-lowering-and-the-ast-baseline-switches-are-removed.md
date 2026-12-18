# D1510: the typed IR is the MSIL backend's only body lowering; the AST baseline switches are removed (docs/70 phase 4c part 33)

**Status:** accepted; implemented. Step 3 of the MSIL AST deletion (docs/70 section 13). Follows D1438 (the same step on the JVM), D1404 and D1489.

## Context

D1167 made the typed IR the default MSIL lowering with a per-function fallback to the AST lowering, D1207 and D1404 made a function left on the AST path a build error (strict mode, on for every package), and D1489 emptied `strictTolerated`: no refusal reason is tolerated. A build with the switches at their defaults therefore never emits an AST-lowered body; the AST baseline (`LYRIC_MSIL_VIA_TIR=0`, `LYRIC_MSIL_TIR_STRICT=0`, `--no-via-tir`) existed only for comparison and for bisecting.

## Decision

- **No fallback.** `TirLower.viaTirRequested` and `TirLower.strictFor` are deleted. Every site that returned the AST lowering when the typed IR was not requested is gone, and the census check `addTirStrictDiagnosticsMsil` always runs: a function the typed IR cannot lower is `error[I0004]` naming the function and the construct (and T0167 for the opaque-field case of D1493). The AST lowering still runs for the headers of the items (step 4 builds them without bodies, step 5 deletes it) but no body of it reaches the output of a build that succeeds.
- **The switches go (clean break, D132).** `LYRIC_MSIL_VIA_TIR=0` and `LYRIC_MSIL_TIR_STRICT` are no longer read. `LYRIC_MSIL_VIA_TIR=1` (`--via-tir`) stays as the report request, as `LYRIC_JVM_TIR_REPORT` does on the JVM. `--no-via-tir` is an error for `--target dotnet` that names the flag, as it is for `--target jvm` (D1438); for native it is still accepted and ignored.
- **Scripts.** The AST-versus-TIR comparisons of `msil-via-tir-e2e.sh`, `msil-via-tir-project-e2e.sh`, `msil-via-tir-restored-e2e.sh`, `msil-via-tir-erased-member-e2e.sh`, `msil-via-tir-restored-overload-e2e.sh`, `msil-via-tir-restored-valuegeneric-e2e.sh`, `msil-via-tir-restored-byref-e2e.sh` and `tir-impl-inherits-e2e.sh` become checks against the specified output (every one already had one). `msil-skip-ast-mono-e2e.sh` compared strict with non-strict builds of every library manifest and is deleted (its project and restored e2e scripts run in their own steps); `msil-via-tir-census.sh` no longer builds a baseline to excuse a manifest (a manifest that does not target dotnet, F0054 or F0055, is skipped); `run-ci-job-steps.py` has no `off` mode for either backend.
- **#9043 (MSIL half) is pinned.** An `impl` in one package of an interface of another, whose method is written without `self` and whose `requires:` calls a bare `@pure` helper of the interface's package, builds and asserts the clause on dotnet, for the interface's package restored from a DLL and for a sibling package of the same project (`msil-impl-inherits-foreign-e2e.sh`). The sibling form needed no registration of the interface beyond what `Lyric.Pipeline` already does as each package is built; what failed was `readCarriedMethodContracts` counting the implicit receiver slot (fixed by #10163), and the T0123 of the AST path, which this decision deletes.

## What remains of the AST lowering

The AST lowering of items is still built for each item's header and the wire bindings (step 4 and step 5 of docs/70 section 13).
