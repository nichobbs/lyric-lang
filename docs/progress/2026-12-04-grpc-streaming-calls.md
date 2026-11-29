# lyric-grpc: client-streaming and bidirectional calls (docs/72 slice 9)

Slice 9 of `docs/72-h2-client-role-plan.md`. Decision: D805.

## What shipped

- Client (`Grpc.Client`, re-exported by `Grpc`): `openCall`, `sendMessage`, `halfClose`, `receiveMessage`, `finishClientStream`, `cancelCall`, `closeCall`, `callClientStreaming`, with the `GrpcCall` handle in `Grpc.Types`. One implementation for dotnet and the JVM over `H2Client`.
- Server (`Grpc.Server`, registered through `Grpc`): `addClientStreaming` and `addBidiStreaming`; handlers read through `next()` and answer through `emit`; the call is dispatched on its headers; per-call inbox bounded by the stream window, credited as `next()` consumes; RST_STREAM(NO_ERROR) after an early response.
- Tests: `streaming_tests.l` (25, both targets), `interop/tests/streaming_interop_dotnet_tests.l` (8, `Grpc.Net.Client`), `interop/tests/streaming_interop_jvm_tests.l` (15, grpc-java as client and as server).
- Docs: `lyric-grpc/README.md`, `docs/72` (header, slice row), `docs/37` status note, the book's lyric-grpc section and matrix row, `CLAUDE.md`.

## Not done

- The streaming API on native: it compiles and the existing native suites pass (78 tests), but running it needs the native gRPC server (#9408); TLS streaming interop; `Grpc.Net.Client`-hosted server for our client; typed `Stream[T]`; slice 10.

## Findings

- JVM `[B` versus `Object[]` cast on a gzip-decoded message read through a pattern-bound `Some(b)`; worked around by copying (see D805).
- Extern `IAsyncStreamWriter<T>` receiver erased to `<object>` (docs/66 gap 2); worked around in the test by typing the request as `object`.

## Verification

Container without Docker; toolchain `cp -r /home/user/tc-72-s8 /home/user/tc-72-s9` with `env.sh` pointed at the worktree (no stdlib file changed, so the prebuilt bundle is current).

```
source /home/user/tc-72-s9/env.sh
$LYRIC restore --manifest lyric-grpc/lyric.toml
$LYRIC test --manifest lyric-grpc/lyric.toml                       # dotnet
env -u JAVA_TOOL_OPTIONS $LYRIC test --manifest lyric-grpc/lyric.toml --target jvm
$LYRIC test --manifest lyric-grpc/lyric.toml --target native
$LYRIC restore --manifest lyric-grpc/interop/lyric.toml --target jvm
scripts/ci/grpc-interop.sh                                          # dotnet interop
```

Results (after rebasing onto D806): `lyric-grpc` dotnet 11 files, 0 failed (`streaming_tests.l` 25); JVM 9 files, 0 failed (`streaming_tests.l` 25); native 5 files, 78 tests, 0 failed (nothing streaming runs there); interop project dotnet 3 files, 0 failed (`streaming_interop_dotnet_tests.l` 8, plus the 12 and 6 existing); interop JVM 3 files, 0 failed (`streaming_interop_jvm_tests.l` 15, plus 12 and 6). `scripts/audit-axioms.sh`, `scripts/audit-kernel-stubs.sh`, `scripts/ci/check-workflow-size.sh` clean (`ci.yml` untouched).

`client_h2_tests.l` "server streaming: closeStream cancels the call and wakes a blocked reader" was flaky with the prebuilt toolchain before the rebase (it also failed on a pristine `origin/main`); it passed in all runs after it.
