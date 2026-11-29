# lyric-grpc: no SDK dependency, interop project (docs/72 slice 10)

Slice 10 of `docs/72-h2-client-role-plan.md`. Decision: D806.

## What shipped

- `Grpc.Kernel.Net` and `Grpc.Kernel.Jvm` deleted from `lyric-grpc`, with the `legacy-client` feature, the `dotnet`/`jvm`/`native` features (`[features]` is gone; the native gates are `@cfg(not(target = "native"))`) and the `[nuget]` and `[maven]` tables. `lyric-grpc/lyric.toml` declares only `Lyric.Auth` and `Lyric.Resilience`.
- `Grpc.checkRateLimit` is the `Lyric.Resilience` token bucket on every target (it was `System.Threading.RateLimiting` on dotnet); tests merged and split into `rate_limit_tests.l` and `rate_limit_contract_tests.l`. The limiter test file now also runs on native.
- `lyric-grpc/interop/`: separate project with the SDK peers (`Grpc.Interop.Net`, `Grpc.Interop.Jvm`) and the four peer tests.
- CI scripts: `scripts/ci/grpc-interop.sh` (new), `jvm-ecosystem-suites.sh` (`grpc-interop` suite), `native-backend-self-tests.sh`, `tir-census.sh`, `build-example-packages.sh`, `test-multi-package-examples.sh`; `ci.yml` (grpc step, bridge-test restore path).
- Docs: `lyric-grpc/README.md` and `lyric.toml` header, docs/37 status, docs/72, `CLAUDE.md`, the book's lyric-grpc section and matrix row.

## Not done

- `jvm_auto_ffi_bridge_self_test.l` (now builds `lyric-grpc/interop/lyric.toml`), `cli_build_self_test.l`, `cli-args-e2e.sh` (uses a synthetic Maven manifest, unchanged) and `tir-census.sh` were not run: the container cannot build the compiler or run those jobs. The same build was run through the CLI (below).
- TLS against the SDK peers (as D804).

## Verification

Container without Docker; toolchain `cp -r /home/user/tc-72-s8 /home/user/tc-72-s10` with `env.sh` pointed at the worktree (no stdlib file changed).

```
source /home/user/tc-72-s10/env.sh
$LYRIC test --manifest lyric-grpc/lyric.toml                                            # dotnet: 10 modules passed, 0 failed (132 tests)
env -u JAVA_TOOL_OPTIONS $LYRIC test --manifest lyric-grpc/lyric.toml --target jvm     # JVM
$LYRIC test --manifest lyric-grpc/lyric.toml --target native                            # native (clang)
bash scripts/ci/grpc-interop.sh $LYRIC                                                  # dotnet interop: 2 modules, 18 tests
$LYRIC restore --manifest lyric-grpc/interop/lyric.toml                                 # NuGet and 21 Maven artifacts
env -u JAVA_TOOL_OPTIONS $LYRIC test --manifest lyric-grpc/interop/lyric.toml --target jvm   # JVM interop: 12 + 6 tests, 2 modules passed
$LYRIC build --manifest lyric-grpc/interop/lyric.toml --target jvm                       # what the bridge self-test runs: built, rc 0
bash scripts/audit-axioms.sh; bash scripts/audit-kernel-stubs.sh; bash scripts/ci/check-workflow-size.sh
```
