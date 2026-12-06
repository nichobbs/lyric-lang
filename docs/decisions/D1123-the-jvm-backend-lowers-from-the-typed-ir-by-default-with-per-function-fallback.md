# D1123: the JVM backend lowers from the typed IR by default, with a per-function fallback to the AST lowering

Status: accepted; shipped (docs/70 phase 4b, part 8: step 2 of the endgame of D930, the analogue of D859). Reorders the endgame of D1122.

## Decision

`lyric build --target jvm` (and `lyric test`, `lyric run`) lowers every function the typed IR covers from the typed IR and keeps the others on the AST lowering, as `--via-tir` did. `LYRIC_JVM_VIA_TIR=0` (`lyric build --no-via-tir`) is the AST baseline, kept for the per-step comparisons and for bisecting; `LYRIC_JVM_VIA_TIR_SKIP` keeps named functions on the AST path. `--via-tir` (`LYRIC_JVM_VIA_TIR=1`) no longer changes what is lowered: it asks for the report (how many functions were lowered from TIR, each fallback and its reason). The report is also printed when `LYRIC_JVM_VIA_TIR_TRACE=1` or `LYRIC_JVM_TIR_CENSUS_FILE` is set, and not otherwise, so the stderr of a default build is the AST path's. The three census jobs of `ci.yml` no longer set `LYRIC_JVM_VIA_TIR`: they run the default and keep publishing the fallback report (D1122).

## Why the order changed

D930 planned the flip for the point where the fallback report is zero. It is not zero, and the remaining groups do not go with more lowering: the `Tir.Mono` instances the builder does not produce, the `impl`s that inherit contracts of an interface of another file, and restored dependencies, whose interface form is phase 5 (#9737). Native flipped with per-function fallback (D859) and went to strict mode and deletion later (D909), and the JVM follows it: a function the typed IR does not cover stays on the AST lowering, counted with its reason, and both paths interoperate under the rules of D932. Strict mode (D1124, a build with a fallback fails) and the deletion of the AST lowering (D1125) stay behind zero. The flip does not wait, because the corpus comparison of D1122 is the evidence that matters: with the default on, every step of the three `compiler-self-tests-jvm` jobs gives the result it gives with `LYRIC_JVM_VIA_TIR=0`.

## One more finding of the corpus

The flip needed a change to the replaced function's lambdas (#9735): a function lowered from TIR leaves the AST lowering's lambda classes in the jar, so `closure-zero-overhead-jvm` counted both. `Jvm.Codegen` now drops the `$Lambda$` classes only the replaced function created, and the ones only they created. The shared classes (`$Ref$` place references, `$Sam$` adapters; each is created once per shape for every function that needs it) are never dropped: the first version of the change dropped a `$Ref$` class that an AST function still used, and `lyric-grpc/interop` failed with a `NoClassDefFoundError` on it. The assertion now passes with the default on and off (3 boxing calls against a budget of 3).

## The release contract policy

`Lyric.Tir.Contracts` knows contracts on or off, not the release policy of book chapter 17, section 17.4 (`ensures:` and the `requires:` of non-`pub` functions unchecked). `release-contracts-e2e.sh`, which `compiler-self-tests-core` runs on `jvm` and `dotnet`, found the TIR lowering checking every clause in a `--release` build (a script outside the three JVM jobs, so the local corpus had not covered it). A package whose file carries the release marker (`__lyric_release_elide`, and not `@proof_required`) is therefore given to the JVM lowering as not contract-elaborated: its functions with clauses stay on the AST lowering, which applies the policy, and are counted as `a function with contracts`. The native backend does not apply the policy either (`release-contracts-e2e.sh native` fails on main; it is not run in CI); that is tracked separately.

## Verification

`scripts/ci/run-ci-job-steps.py <job> on|off` and `scripts/ci/jvm-census-diff.sh` over the three jobs: no step differs. `on` is now the default (with the census file), `off` sets `LYRIC_JVM_VIA_TIR=0`. `assert-no-box-jvm.sh` passes in both modes.
