# D1560 — A native `Mutex` and `Semaphore` are freed with their last reference

**Status:** shipped

An AddressSanitizer run of the native `lyric-grpc` suites (the one the previous progress entry said was missing) reported leaks of 16 to 100 KB per suite. None was a Lyric record or a reference cycle: every one was the malloc'd slot behind a `Std.HttpServerHost.Mutex` or `Semaphore`, from `Grpc.Server.openServer`, `serveConnection`, `Grpc.Client.openChannel`, `newRpc` and `Std.HttpEngine.H2Client.h2Connect` and `h2StartCall`.

## Context

On native `newMutex` and `newSem` malloc a `lyric_mutex_*` / `lyric_sem_*` slot and held its address in a `ref record` with a `Long` field. Nothing tied the slot to the record's life, so it was freed only by an explicit `releaseMutex` / `releaseSem`. Each owner then had to know when no thread could still reach the lock: the gRPC server counted holders per call (#10248) and left the per-connection lock, the per-server locks and all of `H2Client`'s locks unreleased. `H2Client` cannot release by hand at all: a caller holds an `H2Call` after `h2Close`, and `h2NextEvent` still takes the connection's lock. Each connection leaked four slots, each call two, each channel three, each server three.

## Decision

1. **`Mutex` and `Semaphore` are `opaque type`s with `@nativeDtor` (D283)** in `lyric-stdlib/std/_kernel_native/http_server_host.l`: `@nativeDtor("lyric_mutex_free")` and `@nativeDtor("lyric_sem_free")`, over one `var handle: NativePtr[Byte]` field. The slot is destroyed and freed when the last reference drops, on whichever thread drops it. A task that captured a lock keeps it alive; a lock cannot be freed under a thread that still holds a reference.
2. **`lyric_mutex_free` / `lyric_sem_free`** in `lyric-rt/src/lyric_rt.c` (common to POSIX, Windows and wasm32, over each platform's `_destroy`): destroy, then `free`, and a NULL argument is a no-op.
3. **`releaseMutex` / `releaseSem` stay**, as an optional early free: they take the pointer out of the object, store NULL and call the same function, so a release followed by the destructor, or a second release, frees once. Their contract is unchanged (no thread may hold or wait on the lock, no use afterwards). They remain a no-op on dotnet and the JVM. Existing callers are valid as they are; the holder counting in `Grpc.Server` and the releases in `Std.HttpServer` are now redundant on native and are not removed here (#10311).

No change to the dotnet or JVM kernels, to the compiler, or to the public API of any package.

## Verification

- `lyric_rt_test.c` allocates a slot as the kernel does, uses and frees it, and passes NULL (`make -C lyric-rt test`).
- `llvm_ffi_self_test.l` (AddressSanitizer): 2000 iterations of a record holding a `Mutex` and a `Semaphore`, half released early, one released twice, none leaking and none double-freed; and 200 tasks that capture a lock whose creating frame is gone.
- The native `lyric-grpc` suites relinked with `-fsanitize=address` and every generated function marked `sanitize_address`: no memory error in any module; `server_connection_tests` and `client_h2_tests` have no leak at all; `server_tests`, `server_h2_tests` and `streaming_tests` drop from 16, 101 and 85 KB to 0.3, 51 and 47 KB. What remains is under `runGuarded` in the handler-panic tests only: native recovers a panic with a `setjmp` point and the abandoned frames' reference counts leak by design (D1509).
- `http_server_host_tests`, `http_server_stop_tests`, `http_h2client_tests`, `task_native_tests` and `tcp_host_tests` on native; `lyric-grpc` on native (9 suites).
