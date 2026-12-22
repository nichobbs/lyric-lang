# Manual lock release, holder counting and the lifetime gate removed (D1562)

With D1560 a native `Mutex` or `Semaphore` is freed with its last reference, so the code written to free them by hand or to keep a freed one out of reach is gone (#10311): `Call.holders` and `releaseCall` in `Grpc.Server`, the link and exchange counting and the per-request release in `Std.HttpServer`, the process-wide lifetime gate with the listener's `released` flag and puller count (D996), the releases in `Grpc.Client` and `lyric-ws`, and `releaseMutex`, `releaseSem` and `releaseWorkerSet` from the three `Std.HttpServerHost` kernels.

A late pull or stop after a listener has stopped still answers, through the stop's credit on `available` and the `stopping` flag; the stop and server suites pass on dotnet, the JVM and native, `lyric-grpc` and `lyric-ws` on native, and the native gRPC suites under AddressSanitizer show no memory error. The C runtime keeps `lyric_gate_lock` for `lyric_guarded_call`.
