# D1167: the dotnet backend lowers from the typed IR by default, with a per-function fallback to the AST lowering (docs/70 phase 4c, part 9, step d)

**Status:** accepted; implemented. The analogue of D859 (native) and D1123 (JVM); reorders the endgame of D961 as D1123 did. Supersedes the job-switch part of D1165.

## Decision

`lyric build --target dotnet` (and `lyric test`, `lyric run`, the REPL and every in-process compile of the compiler itself)
lowers each function the typed IR covers from the typed IR and keeps the others on the AST lowering, counted with its reason, as
`--via-tir` did. `LYRIC_MSIL_VIA_TIR=0` (`lyric build --no-via-tir`) is the AST baseline, kept for the per-step comparisons
and for bisecting. `--via-tir` (`LYRIC_MSIL_VIA_TIR=1`) no longer changes what is lowered: it asks for the report (how many
functions were lowered from TIR, each fallback and its reason); the report is also printed with `LYRIC_MSIL_VIA_TIR_VERBOSE=1` or
`LYRIC_MSIL_TIR_CENSUS_FILE` (D1165) and not otherwise, so the stderr of a default build is the AST path's.

The AST middle end (the monomorphiser and the lambda lifting) still runs and its output is what a fallback function and its
callers use; both paths interoperate under the rules of D932. The deletion of the AST monomorphiser and of the AST lowering is
step (g), once the report is empty. The repository variable `MSIL_VIA_TIR_CI` of D1165 existed for the diagnostic run and for this flip, it was not a toggle for the owner (a variable that changes every pull request's dotnet jobs at once is an early flip for unrelated work), and this decision removes it. The three census jobs of D1165 set only `LYRIC_MSIL_TIR_CENSUS_FILE` (the repository variable
that switched them is gone, and `ci.yml` is under its size ceiling: the file path is short for that reason); a dotnet job gives the
AST baseline with `LYRIC_MSIL_VIA_TIR=0` in its `env:`.

## Why the flip does not wait for an empty report

The groups that remain do not go with more lowering of the same kind: the AST middle end's own copies of generics (about 100
in the libraries, no TIR body, which vanish when the AST monomorphiser stops, step g), the `buffer[T]`/`array[N, T]` family (the
AST path's List-backed form, a design question of its own, #2539), nominal and extern-type aliases the headers still spell
differently (headers come from TIR in step e). A function the typed IR does not cover stays on the AST lowering and works, so the
corpus comparison is the evidence that matters: every step of the dotnet CI jobs gives the same result as with
`LYRIC_MSIL_VIA_TIR=0`.

## The release contract policy

`Lyric.Tir.Contracts` knows contracts on or off, not the release policy of book chapter 17, section 17.4 (`ensures:` and the
`requires:` of non-`pub` functions unchecked). `release-contracts-e2e.sh` (run by `compiler-self-tests-core`, outside the jobs of
D1165, so the local corpus had not covered it) found the default checking every clause in a `--release` build on dotnet, as it
did on the JVM (D1123). A package whose file carries the release marker (and is not `@proof_required`) is given to the lowering
as not contract-elaborated: its functions with clauses stay on the AST lowering, which applies the policy, counted as `a function
with contracts`. The dotnet lowering of the policy itself is the deletion step's.

## Verification

The flip's own pull request is the corpus run: every dotnet job of `ci.yml` builds through the typed IR by default, so a step whose
result differs from main's fails there. Locally: `msil-via-tir-e2e.sh`, the library census (no regression), `make ilverify` with the
default on, and the test suites of the libraries with the default on and with `LYRIC_MSIL_VIA_TIR=0`.
