# Incremental-build benchmark installs Z3

`incremental-bench.yml` now installs Z3 as `ci.yml` does. Its `dev` scenario
runs `verifier_self_test`, which needs a real solver, so the run stopped at
"self-test verifier failed" once the JDK failure (#10314) was out of the way.
