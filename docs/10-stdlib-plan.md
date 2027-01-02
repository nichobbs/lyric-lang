# 10 — Standard Library Implementation Plan

## Overview

The Lyric standard library is designed to be safety-oriented, minimal, and composable. It prioritizes:

- **Result-based error handling** over exceptions
- **Explicit effect surfaces** (io, http, clock, env)
- **Opaque wrappers** around host runtime objects where needed
- **Contract-driven APIs** with preconditions, postconditions, invariants
- **Small, focused modules** rather than monolithic subsystems

The BCL serves as runtime implementation support only; the stdlib's surface API is pure Lyric.

## Design Principles

1. **No reflection**. The stdlib is source-generated or hand-written; reflection is not an option.
2. **Error model**: All IO and network operations return `Result<T, E>` where E is a domain-specific error union.
3. **Effect model**: Operations with side effects (console, file, network) are marked explicitly in the API.
4. **Contracts first**: Public functions declare preconditions and postconditions; contracts are checked at runtime in `@runtime_checked` modules.
5. **Opaque domain types**: Core domain abstractions (File, Path, HttpResponse) are opaque; DTOs for wire transfer are exposed records.

## Phase 1 — Spec and shape (shipped; historical wording)

**Goal**: Define stdlib source layout and decide what stays in Lyric source vs. F# shim.

> **Note:** Phase-1 framing originally split the stdlib between a Lyric
> surface and an F# implementation shim (`Lyric.Stdlib/Stdlib.fs`).
> That shim was deleted entirely in D-progress-140; the boundary today
> is `lyric-stdlib/std/_kernel/*.l` (audited externs to the BCL via
> `extern type` / `extern package`) with the rest of the stdlib in pure
> Lyric.  The "F# shim boundaries" sub-section below records the
> original plan; do not extend it with new F# entries.

### Deliverables

1. **Source layout**

   ```
   lyric-stdlib/std/
     ├── core.l          (primitives, Option, Result, slice helpers)
     ├── errors.l        (ParseError, IOError, HttpError)
     ├── parse.l         (safe primitive parsing)
     ├── string.l        (string helpers)
     ├── io.l            (FFI boundary: System.Console/System.IO extern declarations)
     ├── console.l       (safe console wrappers)
     ├── file.l          (safe file wrappers)
     ├── directory.l     (safe directory wrappers)
     ├── path.l          (platform-aware path helpers)
     ├── stream.l        (stream interfaces)
     ├── http_host.l     (FFI boundary: System.Net.Http extern declarations)
     ├── http.l          (safe HTTP client/request/response wrappers)
     ├── rest.l          (typed REST client: RestClient, RestAuth, RestError)
     ├── environment_host.l (FFI boundary: process environment)
     ├── environment.l   (safe env/args/process helpers)
     ├── time_host.l     (FFI boundary: clocks/timers)
     ├── time.l          (Instant, Duration, Clock, Timer)
     ├── log_host.l      (FFI boundary: diagnostic sinks)
     ├── log.l           (Logger interface and Log helpers)
     ├── task.l          (Task/Cancellation source shapes)
     └── app.l           (minimal app host/config wrapper)
   ```

2. **API surface decisions**
   - `Option[T]` and `Result[T, E]` as generic unions
   - Safe constructors: `tryFrom`, `from` (panics), `unwrapOr` combinators
   - `TryParse`-style parsing functions for primitives
   - Slice operations: `map`, `filter` (Phase 2 once higher-order functions work)

3. **Error model**
   - Define `IOError` union (NotFound, PermissionDenied, IoError, etc.)
   - Define `HttpError` union (ConnectionFailed, Timeout, BadStatus, etc.)
   - Define `ParseError` for string/number parsing

4. **F# shim boundaries** (historical — superseded by
   `lyric-stdlib/std/_kernel/`; `Lyric.Stdlib/Stdlib.fs` deleted in
   D-progress-140)
   - ~~`Lyric.Stdlib.Console` (Println, Print, PrintlnAny)~~ — now
     `lyric-stdlib/std/_kernel/console_host.l`.
   - ~~`Lyric.Stdlib.Contracts` (Expect, Assert, Panic)~~ — built-ins
     resolved by the typechecker; no host shim needed.
   - ~~Future: `Lyric.Stdlib.IO`, `Lyric.Stdlib.Http` (hand-curated wrappers)~~
     — shipped as `_kernel/file_host.l` + `_kernel/http_host.l` etc.

### Status

- ✅ Generic Option/Result unions in core.l
- ✅ IO and Http FFI boundary stubs created
- ✅ Test harness updated to inline all stdlib files
- ✅ Error model unions defined (`IOError`, `HttpError`, `ParseError`)
- ✅ Parse error handling shipped — `Std.Parse.tryParse{Int,Long,Double,Bool}`
  return `Result[T, ParseError]` with explicit `Empty / NotANumber / OutOfRange`
  variants (D-progress-014; subsequent collapse onto BCL's `TryParse`)

---

## Phase 2 — Core coverage (shipped)

**Goal**: Flesh out primitives, containers, and safe parsing.

### Deliverables

1. **Primitive runtime types** (already in emitter)
   - `String`, `Char`, `Int`, `Long`, `Float`, `Decimal`
   - `Bool`, `Unit`
   - `Range` / `Subrange` type support

2. **Generic container types**
   - `Option[T]` with `some`, `none`, `unwrapOr`, `map` (Phase 2.5 once higher-order works)
   - `Result[T, E]` with `ok`, `err`, `unwrapOr`, `unwrapErrOr`, `mapResult` (Phase 2.5)
   - `List[T]` / `Seq[T]` stubs (Phase 3 when collections have real CLR shape)
   - `Map[K, V]` stubs (Phase 3)
   - `Set[T]` stubs (Phase 3)

3. **Safe constructors and parsing**
   - `Int.tryParse(s: in String): Result[Int, ParseError]`
   - `Long.tryParse(s: in String): Result[Long, ParseError]`
   - `Double.tryParse(s: in String): Result[Double, ParseError]`
   - `Guid.tryParse(s: in String): Result[Guid, ParseError]`
   - `String.toInt()`, `String.toLong()`, `String.toDouble()` (panic on failure)
   - `String.trim()`, `String.startsWith()`, `String.endsWith()`, `String.substring()`

4. **Contract-safe slice and collection operations**
   - `List.map`, `List.filter`, `List.fold` (when higher-order functions work)
   - `Map.get`, `Map.add`, `Map.remove`
   - `String` concatenation, comparison, encoding helpers

5. **Standard error unions**

   ```lyric
   pub union ParseError {
     case InvalidFormat(input: String, expected: String)
     case OutOfRange(value: String, bounds: String)
   }

   pub union IOError {
     case FileNotFound(path: String)
     case PermissionDenied(path: String)
     case IoError(path: String, message: String)
   }
   ```

### Milestones

- **P2.1**: Option/Result with all combinators
- **P2.2**: Safe parsing for all numeric types
- **P2.3**: String operations and error unions finalized
- **P2.4**: Slice/basic collection helpers

---

## Phase 3 — IO foundation (shipped)

**Goal**: Safe, `Result`-based file and console I/O.

### Deliverables

1. **Console I/O** (backed by `lyric-stdlib/std/_kernel/console_host.l`)
   - `Console.print(s: in String): Unit`
   - `Console.println(s: in String): Unit`
   - `Console.readLine(): Result[String, IOError]`
   - `Console.error(s: in String): Unit` (stderr)

2. **File operations**
   - `File.readText(path: in String): Result[String, IOError]`
   - `File.writeText(path: in String, text: in String): Result[Unit, IOError]`
   - `File.readBytes(path: in String): Result[slice[Byte], IOError]`
   - `File.writeBytes(path: in String, bytes: in slice[Byte]): Result[Unit, IOError]`
   - `File.exists(path: in String): Bool`

3. **Path operations**
   - `Path.join(base: in String, relative: in String): String`
   - `Path.extension(path: in String): String`
   - `Path.basename(path: in String): String`
   - `Path.dirname(path: in String): String`
   - `Path.isAbsolute(path: in String): Bool`
   - `Path.isRelative(path: in String): Bool`

4. **Directory operations**
   - `Directory.exists(path: in String): Bool`
   - `Directory.create(path: in String): Result[Unit, IOError]`
   - `Directory.createRecursive(path: in String): Result[Unit, IOError]`
   - `Directory.enumerate(path: in String): Result[slice[String], IOError]`
   - `Directory.enumerateFiles(path: in String): Result[slice[String], IOError]`
   - `Directory.enumerateDirectories(path: in String): Result[slice[String], IOError]`
   - `Directory.delete(path: in String): Result[Unit, IOError]`
   - `Directory.deleteRecursive(path: in String): Result[Unit, IOError]`

5. **Stream abstractions** (lightweight wrappers)
   - Simple byte/text stream interfaces
   - Explicit buffer / size control
   - Resource cleanup with explicit `close()` and `defer`

6. **Error model refinement**
   - All fallible IO returns `Result<T, IOError>`
   - No hidden exceptions from stdlib code
   - Boundary between safe stdlib and unsafe BCL is explicit

### Milestones

- **P3.1**: Console I/O source API drafted (`print`, `println`, `error`, `readLine`)
- **P3.2**: File read/write source API drafted with `Result[T, IOError]`
- **P3.3**: Path and directory source APIs drafted
- **P3.4**: Stream interfaces drafted; concrete stream handles still pending

---

## Phase 4 — HTTP / networking (shipped)

**Goal**: Safe, `Result`-based HTTP client and server foundations.

### Deliverables

1. **HTTP types**
   - `HttpMethod` enum: GET, POST, PUT, DELETE, PATCH, HEAD, OPTIONS ✅
   - `Headers` (opaque wrapper around BCL headers) ✅ marker type drafted
   - `HttpRequest` opaque type ✅
   - `HttpResponse` opaque type ✅

2. **HTTP client APIs**
   - `Http.sendAsync(request: in HttpRequest): Result[HttpResponse, HttpError]` ✅
   - `Http.getAsync(url: in String): Result[HttpResponse, HttpError]` ✅
   - `Http.postAsync(url: in String, body: in String): Result[HttpResponse, HttpError]` ✅
   - `Http.withJsonBody(request: in HttpRequest, json: in String): HttpRequest` ✅
   - `Http.withBytesBody(request: in HttpRequest, contentType: in String, bytes: in slice[Byte]): Result[HttpRequest, HttpError]` ✅ — a binary body sent byte for byte on every target (dotnet, JVM, native, wasm module); `InvalidHeader` for an empty or unsafe content type; replayed by `retry`
   - `Http.withHeader(request: in HttpRequest, key: in String, value: in String): Result[HttpRequest, HttpError]` ✅ — rejects a reserved framing-header name (`Host`/`Connection`/`Content-Type`/`Content-Length`, case-insensitive) with `HttpError.ReservedHeader` instead of producing a duplicate header line on the wire (#6658), and a non-token name or a value containing CR, LF or NUL with `HttpError.InvalidHeader` (#7251)

3. **Response parsing**
   - `HttpResponse.statusCode: Int` (accessor function) ✅
   - `HttpResponse.bodyText(): Result[String, IOError]` ✅ async source shape
   - `HttpResponse.bodyBytes(): Result[slice[Byte], IOError]` ✅ async source shape
   - `HttpResponse.headerNames(): slice[String]` ✅ — the name of every response header, each once, for discovering headers by prefix
   - Status code helpers: `isSuccess()`, `isClientError()`, `isServerError()` ✅

4. **Domain-friendly request/response modeling**
   - `Url` opaque wrapper with parsing ✅ — invariant `isHttpUrlShape`: an `http(s)://` prefix, a non-empty host, no space or control character (#7251)
   - `Uri` (same as Url, alias) ✅
   - Explicit status-code handling (no implicit exceptions) ✅
   - JSON serialization built on source generators

5. **Error model**

   ```lyric
   pub union HttpError {
     case ConnectionFailed(url: String, message: String)
     case Timeout(url: String, durationMs: Long)
     case BadStatus(url: String, statusCode: Int)
     case InvalidUrl(url: String)
     case Transport(url: String, error: IOError)
     case ReservedHeader(url: String, name: String)  // #6658
     case InvalidHeader(url: String, name: String)   // #7251
   }
   ```

6. **High-level helpers**
   - `Http.retry(request, maxAttempts, backoffMs): Result[HttpResponse, HttpError]` ✅ immediate retry shape
   - `Http.timeout(request, durationMs): Result[HttpResponse, HttpError]` ✅ shipped via D-progress-070 (real BCL timeout threading)
   - `Http.followRedirects(response): Result[HttpResponse, HttpError]` ✅ shipped via D-progress-070 (configurable redirect policy)
   - Cancellation tokens threaded through every `*Async` entry ✅ shipped via D-progress-070 (gated on the C2 async chain)

### Milestones

- **P4.1**: Basic HTTP client drafted (GET, POST with string bodies)
- **P4.2**: Response parsing and error handling drafted
- **P4.3**: Retry source shape drafted; timeout / redirects / cancellation shipped via D-progress-070
- **P4.4**: JSON serialization integration ✅ shipped via D-progress-030 / D-progress-043..046 / D-progress-060

---

## Phase 5 — Application basis and runtime support (shipped)

**Goal**: Environment, time, logging, and minimal app host.

### Deliverables

1. **Environment and process**
   - `Environment.getVar(key: in String): Result[String, IOError]` ✅
   - `Environment.getVarOrDefault(key: in String, default: in String): String` ✅
   - `Environment.args(): slice[String]` ✅ (the program's own arguments on every target, no entry for its path, D1500)
   - `Environment.exitCode(code: in Int): Never` ✅
   - `Environment.isWindows(): Bool` ✅ (`@experimental`): platform check for choosing platform-specific behaviour

2. **Time and scheduling**
   - `Clock` interface (trait for injecting time in tests) ✅
   - `Clock.now(): Instant` ✅ interface shape
   - `Duration` opaque type ✅
   - `Duration.seconds(n: in Long): Duration` ✅
   - `Duration.millis(n: in Long): Duration` ✅
   - `Timer.sleepAsync(d: in Duration): Unit` (async) ✅
   - ISO 8601 parsing for `Instant` ✅

3. **Logging / diagnostics**
   - `Logger` interface (trait-based) ✅
   - `Log.info(msg: in String): Unit` ✅
   - `Log.error(msg: in String): Unit` ✅
   - `Log.debug(msg: in String): Unit` ✅
   - `Log.warn(msg: in String): Unit` ✅
   - Structured logging helpers (key-value pairs) ✅

4. **Concurrency support**
   - `async`-friendly APIs on stdlib types
   - `Task` / promise wrappers (lightweight over .NET Task) ✅ source shape
   - `protected type` examples around shared state
   - Cancellation token integration ✅ source shape
   - `Task.runWithin[T](timeoutMs, f): Option[T]` — bounded-wait execution
     of an arbitrary `() -> T` closure, with a real preemptive bound on
     both `--target dotnet` and `--target jvm` (D-progress-1021, #7461)

5. **Minimal app host**
   - `App.run(main: func Unit): Int` (entry point wrapper) ✅
   - `App.withConfig(configPath: in String): Result[Config, IOError]` ✅
   - `Config` opaque type (raw config loaded; JSON decoding later) ✅
   - Optional dependency injection via wire blocks (Phase 3)

### Milestones

- **P5.1**: Environment access and process control drafted
- **P5.2**: Time APIs and Clock interface drafted
- **P5.3**: Logging framework drafted
- **P5.4**: App host and raw configuration drafted

---

## Phase 6 — Examples and documentation

**Goal**: Flesh out worked examples and demonstrate all stdlib capabilities.

Status: started in `docs/11-stdlib-examples.md`.

### Deliverables

1. **Worked examples expansion**
   - Console application (args, env, logging) ✅
   - File-processing utility (read, parse, filter, write) ✅ first pass
   - Simple HTTP client (GET/POST, error handling, retry) ✅ first pass
   - REST handler sketch (with wire DI) — see `Std.Rest` and `lyric openapi` (D-progress-232) ✅
   - Concurrent task executor (async, cancellation)

2. **Stdlib-focused test coverage**
   - Ensure all public APIs are exercisable
   - Error path testing (file not found, network timeout, etc.)
   - Contract testing (preconditions, postconditions)

3. **Documentation**
   - Stdlib API reference (generated or hand-written)
   - "How to handle errors" guide (Result vs. exceptions) ✅ first pass
   - "How to do IO safely" guide ✅ first pass
   - "How to call .NET BCL" guide (extern boundaries) ✅ checklist started
   - Samples for each major module ✅ partial

---

## Implementation roadmap

```
Phase 1 ✅
├─ Generic Option/Result ✅
├─ IO/Http FFI boundaries ✅
├─ Error model definitions ✅
└─ Test harness updates ✅

Phase 2 ✅
├─ Safe parsing for primitives ✅ (Std.Parse on BCL TryParse)
├─ Container helpers ✅ (map / filter / take / drop / concat on slice[T])
├─ Error unions finalized ✅
└─ String operations ✅

Phase 3 ✅
├─ Console I/O ✅
├─ File operations ✅ (Result[Unit, IOError] surface)
├─ Path/Directory helpers ✅
└─ Stream interfaces ✅; concrete handles still source-API-only

Phase 4 ✅
├─ HTTP client basics ✅
├─ Response parsing ✅
├─ High-level helpers ✅ (retry / timeout / redirect / cancellation; D-progress-070)
└─ JSON integration ✅ (@generate(Json) source-gen; D-progress-030..060)

Phase 5 ✅
├─ Environment & process ✅
├─ Time & scheduling ✅ (Std.Time expansion D-progress-027/039)
├─ Logging framework ✅
└─ App host ✅

Phase 6 (examples & docs)
├─ Worked examples 🔄 first pass in docs/11
├─ Test coverage ✅ (Std.Testing + Property + Snapshot — D-progress-063/064)
└─ Documentation ✅ tutorial shipped (docs/13; D-progress-065)
```

## Parallel work

**Not blocking stdlib**:

- Phase 1 M1.4 (contracts, async, FFI) continues in parallel
- Phase 2 type system features (range subtypes, distinct types, opaque types) can start once M1.4 foundation is solid

**Blocking stdlib progress**:

- Higher-order functions (map, filter) — needs Phase 2.5 (function types as parameters)
- Collections (Map, Set, List) — needs Phase 2 (opaque types, interfaces)
- Protected types — needs Phase 3 (concurrency primitives)

---

## Success criteria by phase

**Phase 1**: Stdlib can express the core abstractions (Option, Result, basic IO)
**Phase 2**: Safe parsing and slice operations work end-to-end
**Phase 3**: A file-processing utility is expressible in pure Lyric
**Phase 4**: A simple HTTP client is expressible; no .NET BCL calls in user code
**Phase 5**: A complete application (with env, logging, DI) is feasible
**Phase 6**: Every public API has a worked example and clear error-handling pattern

---

## Notes

- **Monomorphisation**: Reified CLR generics work for value-typed and reference-typed payloads alike on the self-hosted MSIL path; generic functions are specialised on the typed IR by `Lyric.Tir.Mono` (D1592). The M1.4 "obj-typed Option/Result" carve-out is historical.
- **FFI strategy**: `extern package` / `extern type` declarations in `.l` files (under `lyric-stdlib/std/_kernel/`) list the BCL surface. The self-hosted MSIL bridge resolves these via reflection-driven token tables (`Msil.Ffi`); the F# bootstrap emitter retains its pre-existing hand-routed FFI as part of stage 0.
- **Error propagation**: The `?` operator (if implemented) will turn `Result` failures into early returns; currently explicit `unwrapOr` or pattern matching.
- **Async boundaries**: All async stdlib functions use `async func` and return `Task[T]`. Real `IAsyncStateMachine` synthesis shipped during the C2 chain (D-progress-033..076); the M1.4 blocking shim has been removed.


---

## Stability cut (Q011 / D040)

Every `pub` item in `lyric-stdlib/std/` carries either `@stable(since="1.0")` or `@experimental`.  This table is the authoritative cut list for v1.0.

| Module | Stability | Rationale |
|--------|-----------|-----------|
| `Std.Errors` (`errors.l`) | `@stable` | Core error types used everywhere; stable from day one. |
| `Std.Parse` (`parse.l`) | `@stable` | Primitive parsing is foundational; well-exercised. |
| `Std.Core` (`core.l`) | no `pub` items | Option/Result are compiler-intrinsic; accessed by all importers without `pub`. |
| `Std.Collections` (`collections.l`) | mixed | `mapGet` is `@stable` (maps fundamental); `mapSize`, `mapIsEmpty` are `@experimental` (pending JVM parity validation #3577). Iteration functions `mapKeys`, `mapValues`, `mapEntries`, `mapForEach`, `mapPutAll` are all `@stable(since = "1.0")` (shipped via codegen epics #3511/#3512); `mapKeys`/`mapValues` return `List[K]`/`List[V]` snapshots (the host key/value views stay `_kernel/`-private, no BCL nested type leaks into public signatures). |
| `Std.Collections.Persistent` (`collections_persistent.l`) | `@experimental` | Immutable (never-mutating) list AND map operations extending D038's native-stdlib direction (#684). List: `PersistentList[T]` is a linked cons list (`PLNil`/`PLCons(head, tail, size)`, D-progress-980, #7280) — `plistEmpty`/`plistCons`/`plistHead`/`plistTail`/`plistLength`/`plistIsEmpty` are O(1) and share the list they derive from, `plistLookup`/`plistInsert`/`plistDelete` are O(index), copying only the nodes before the index, and `plistToList`/`plistFromList` are O(n). (It was a bare `slice[T]` until #7280, which made every cons and tail a full copy.) Map (#6570, shipped): `pmapIsEmpty`/`pmapSize`/`pmapLookup`/`pmapContainsKey`/`pmapInsert`/`pmapDelete`/`pmapToList`/`pmapFromList` operate on a bare `slice[MapEntry[K, V]]` (an association list keyed by a caller-supplied `eq: in (K, K) -> Bool` predicate — Lyric has no generic `Eq`/`Ord` interface to dispatch on; a naive-but-correct v1, not a balanced BST, per the original #684 scope); `pmapSize`/`pmapIsEmpty` are O(1), the rest are O(n); `pmapInsert` replaces an existing key's value in place (keeps its position) rather than growing the map. Pure Lyric, no BCL/JVM extern boundary. List ops are cross-target by construction (CI-verified on both `--target dotnet` and `--target jvm`, #6577); Map ops are now **also verified on both targets** — a separate JVM-backend generics-erasure gap (#6708, found while building Map, unrelated to #6568/#6569) that failed field access on an element indexed out of a generic function's returned `List[MapEntry[K, V]]` (or a `slice[MapEntry[K, V]]` parameter, the shape `pmapLookup`/`pmapInsert`/`pmapDelete` actually use) is fixed. `@experimental`, not `@stable` — the module is brand new; promotion to `@stable` awaits real-world usage, matching the `mapSize`/`mapIsEmpty` convention above. Building Map surfaced (and fixed, in the same change) two previously-unknown self-hosted **MSIL** generic-codegen bugs with no prior working precedent anywhere in the codebase, each now covered by a dedicated `lyric-compiler` self-test: #6568 (a union/record case field typed as the enclosing generic type's own open instantiation — a classic cons-list/BST node — or as a container of the enclosing type's own parameter corrupted field reads at runtime; fixed by reifying the enclosing type's own arity before its field loop runs, and by giving `slice[T]`/`List[T]`/`Map[K,V]` container fields the same `MTypeVar`-carrying VAR-form treatment a bare `T` field already had) and #6569 (a generic function whose body invokes a closure parameter inside a loop conditional over a `slice[UserGenericRecord[K, V]]` parameter monomorphized with its first parameter erased to `Object`; found already fixed by unrelated prior work when re-verified against a from-source `main` build). Full detail is in the module's header doc comment. Tests: `lyric-stdlib/tests/collections_persistent_tests.l` (List ops: empty-list edge cases, all operations, non-mutation assertions; both targets) and `lyric-stdlib/tests/collections_persistent_map_tests.l` (Map ops: empty-map edge cases, all operations including overwrite/no-op-delete, non-mutation assertions; both targets, #6708). `Std.Collections.Persistent`-specific MSIL-backend regressions for #6568/#6569 are pinned in `lyric-compiler/lyric/inbundle_generics_self_test.l` and `lyric-compiler/lyric/generic_closure_container_self_test.l`. `PersistentSet[T]` remains an unshipped stretch goal. |
| `Std.String` (`string.l`) | `@stable` | All string helpers; well-tested, stable API. Includes the code-unit / code-point views (`codeUnitAt`, `codePointAt`, `codePoints`, `charAtOrReplacement`) that reach text a `Char` cannot hold (D-progress-1006). |
| `Std.Console` (`console.l`) | `@stable` | `print`, `println`, `error`, `readLine`, `readAll` — basic I/O. `openStdinReader`/`readStdin`/`readStdinWithin` (`@stable(since = "1.2")`, #7451) read raw stdin bytes with a bounded wait on `dotnet` and `jvm`, for self-framing protocols such as JSON-RPC over stdio. `writeStdoutBytes` (`@stable(since = "1.2")`, #7510) writes raw bytes to stdout with no text-encoding step, on all three targets — pairs with the stdin byte reader for a protocol that must control its exact wire bytes (e.g. the LSP `Content-Length` framing writer, whose length is a UTF-8 byte count, not `String.length`'s UTF-16 code units). On `--target jvm`, `print`/`println`/`error`/`readLine` are UTF-8 regardless of the process locale (#7513): the synthesized JVM `main` wrapper (`Jvm.Codegen.emitConsoleUtf8Setup`) rebinds `System.out`/`System.err` to UTF-8 `PrintStream`s before any program code runs, and `Std.ConsoleHost`'s stdin reader decodes explicitly as UTF-8 — without this, a C/POSIX locale (common in containers/CI) decodes/encodes through the JVM's ASCII platform-default charset, turning non-ASCII text output into `?` and mangling non-ASCII stdin. `--target dotnet` was already locale-independent (.NET's console writers are UTF-8 unconditionally). |
| `Std.File` (`file.l`) | `@stable` | `readText`, `writeText`, `fileExists`, `dirExists`, `createDir`. |
| `Std.Directory` (`directory.l`) | `@stable` | `exists`, `create`, `createRecursive`, `enumerate`, `delete`, `deleteRecursive`. |
| `Std.Iter` (`iter.l`) | `@stable` | All slice combinators (`map`, `filter`, `fold`, `find`, etc.). |
| `Std.Math` (`math.l`) | `@stable` | All math helpers: `pi`, `e`, trig, `abs`, `min`/`max`, `gcd`, `lcm`, `pow`, `sqrt`, etc. |
| `Std.Stream` (`stream.l`) | `@stable` | `ByteReader`, `ByteWriter`, `TextReader`, `TextWriter`, `Closable` interfaces. |
| `Std.Log` (`log.l`) | `@stable` | `LogLevel`, `LogField`, `Logger`, `log`/`debug`/`info`/`warn`/`error`. |
| `Std.AnnotationMeta` (`annotation_meta.l`) | `@stable(since = "0.1")` | Runtime reader for `config { }` field annotations the compiler embeds (#6866, #7180, D225): `fieldsWithAnnotation`, `allAnnotatedFields`, `parseAnnotationMeta`, `namedArg`, `positionalArg`, `AnnotatedField`, `AnnotationArg`, `AnnotationMetaError`. dotnet and JVM; native returns `Unsupported` (#8524). Kernel: `Std.AnnotationMetaHost`. |
| `Std.ConfigOverride` (`config_override.l`) | `@stable(since = "0.1")` | Register a value a `config { }` block's initialiser reads before the environment (D230, #7181): `setConfigOverride`, `clearConfigOverride`, `getConfigOverride`, `isSupported`, `ConfigOverrideError`. dotnet (`AppDomain` data) and JVM (system properties); native returns `Unsupported` (#7435). Kernel: `Std.ConfigOverrideHost`. |
| `Std.Coverage` (`coverage.l`) | `@experimental` | The hit counters behind `lyric test --coverage` (#5294, D246): `hit`, `report`, `dumpFromEnv`. Pure Lyric (a protected counter table), the same on every target; the compiler inserts the `hit` calls. |
| `Std.Path` (`path.l`) | `@stable` | `join`, `joinWithin` (confining join for untrusted components), `extension`, `basename`, `dirname`, `isAbsolute`, `isRelative`. |
| `Std.Environment` (`environment.l`) | `@stable` | `getVar`, `getVarOrDefault`, `setVar`, `args`, `exitCode`. `setVar` is real on all three targets (#7546): dotnet/native mutate the real process environment block, JVM backs it with a process-wide overlay that `getVar` and a spawned `Std.Process` child both observe. |
| `Std.App` (`app.l`) | `@stable` | `Config`, `run`, `withConfig`, `Config.path`, `Config.rawText`. |
| `Std.Json` (`json.l`) | `@stable` | `parseJson`, `rootElement`, `getProperty`, `tryGetProperty`, scalar getters, `encodeString`. `@runtime_checked`: `getProperty` and the `get*` getters require `hasProperty` / `isJson*` (#7251). |
| `Std.Time` — core (`time.l`) | `@stable` | `now`, `zeroDuration`, duration constructors, `since`, `plus`, `totalMillis`/`Seconds`, `addMonths`/`Years`/`Days`, `fromEpochMillis`/`Seconds`, `parseOptInstant`, comparison/arithmetic helpers, `toIsoString`. |
| `Std.Time` — DTO helpers (`time.l`) | package-private | `dtoFromEpochMillis`, `dtoFromEpochSeconds`, `dtoUtcDateTime` are internal FFI helpers (not `pub`) — they take/return the host `DateTimeOffset` extern type, so they stay implementation details behind the public `fromEpochMillis`/`fromEpochSeconds` surface. (`findTimeZone` and the kernel `TimeZone` extern surface were removed as dead code in D-N-027/#5237.) A full DateTimeOffset/timezone API is tracked for a future public, non-BCL-leaking design. |
| `Std.Http` — core (`http.l`) | `@stable` | `HttpMethod`, `Url`/`Uri`, `HttpRequest`, `HttpResponse`, `Headers`, core constructors, `request`, `withHeader`, `withJsonBody`/`withTextBody`/`withBytesBody`, `sendAsync`, `getAsync`, `postAsync`, `HttpResponse.*` status helpers, `bodyText`/`bodyBytes`, `HttpResponse.header`/`headerNames`. |
| `Std.Http` — advanced (`http.l`) | `@experimental` | `retry`, cancel/timeout variants (`sendWithCancelAsync`, `getWithCancelAsync`, `postWithCancelAsync`, `sendWithTimeoutAsync`, `getWithTimeoutAsync`, `postWithTimeoutAsync`, `HttpResponse.bodyTextWithCancel`), `clientWithRedirects`, `clientNoRedirects`. Cancellation/retry contract semantics still under design — tracked for stabilisation alongside `@experimental` → `@stable` cuts. |
| `Std.Rest` (`rest.l`) | `@stable` | `RestError` union, `RestAuth` enum, `RestClient` opaque type; `create`, `withAuth`; `get`, `post`, `put`, `patch`, `delete`; `bodyText`, `jsonBody`, `jsonString`, `jsonInt`, `jsonBool`; `statusCode`, `isSuccess`, `ensureSuccess`. |
| `Std.Tls` (`tls.l`) | `@stable` | PEM certificate/private-key loading (docs/61 §3.1, D128, phase 1.1 of epic #5874): `Certificate`/`Identity` opaque types, `TlsVersion` enum, `TlsServerConfig` record (mTLS-ready from v1 per D128 decision 5), `TlsError` union; `Certificate.fromPemFile`/`fromPem`, `Identity.fromPemFiles`/`fromPem`. Backed by `Std.TlsHost` (`_kernel/tls_host.l` / `_kernel_jvm/tls_host.l`); only unencrypted PKCS8 private keys are supported (PKCS1/SEC1/encrypted keys are `Unsupported` on both targets, kept in parity deliberately). |
| `Std.HttpEngine` (`http_engine.l`) | `@experimental` | Pure-Lyric, sans-IO HTTP/1.1 protocol engine (docs/61 §6.1, D128, phase 3.2 of epic #5874, D-progress-694): no externs, no kernel file. `feed(conn, bytes): FeedResult` incrementally parses request bytes into typed events (`NeedMore`, `RequestHead`, `ExpectContinue`, `BodyChunk`, `RequestComplete`, `ProtocolError`); `serializeResponseHead`/`serializeChunk`/`serializeLastChunk`/`serializeFixedLengthBody` produce response bytes. `EngineLimits` (incl. `maxBodyBytes`), `HeaderField`, `Connection`, `ProtocolErrorKind`/`protocolErrorStatus`. Strict RFC 9112 framing (rejects `Content-Length` + `Transfer-Encoding` together, non-final/absent `chunked`, obs-fold, bare CR/LF, missing/duplicate `Host`, oversized bodies, etc. — see the module's own header for the full rationale). `@experimental` because no transport (#5884/#5882) drives it in production yet; the exhaustive (59-case) `lyric-stdlib/tests/http_engine_tests.l` corpus passes identically on both targets. |
| `Std.Testing` (`testing.l`) | `@stable` | `assertEqual`, `assertEqualInt`, `assertTrue`, `assertPanics`, `assertPanicsWith` — the basic assert API plus panic-catching helpers for pinning documented panic behaviour (#1176). |
| `Std.Testing.Property` (`testing_property.l`) | `@experimental` | No shrinking, no `Gen[T]` type-class yet. Full property-test harness tracked for stabilisation. |
| `Std.Testing.Snapshot` (`testing_snapshot.l`) | `@experimental` | No inline diff, no snapshot update workflow yet — tracked for stabilisation. |
| `Std.CoreProof` (`core_proof.l`) | `@experimental` | Proof scaffolding helpers (`identity`, `trueLit`, `assertEq`, etc.); internal to the Phase 4 test suite. |
| `Std.Char` (`char.l`) | `@stable` | Unicode character classification and conversion helpers (`isLetter`, `isDigit`, `isWhitespace`, `toLower`, `toUpper`, `toInt`, `fromInt`, plus `@experimental` `tryFromInt`). `fromInt` accepts only BMP scalar values (surrogates rejected, D-progress-1003); so do `.toChar()` and `s[i]` (D-progress-1006). |
| `Std.Encoding` (`encoding.l`) | `@stable` | UTF-8 encode/decode (`toUtf8Bytes`, `fromUtf8Bytes`, NFC normalization via `_kernel/unicode_host.l`). |
| `Std.Format` (`format.l`) | `@stable` | `format1`–`format6` string interpolation helpers; backing for the `format` builtin. |
| `Std.Sort` (`sort.l`) | `@stable` | In-place list sort (`sortBy`, `sortAscBy`, `sortDescBy`) with comparator. |
| `Std.Set` (`set.l`) | `@stable` | Immutable set backed by `Dictionary<object,object>` (`newSet`, `setAdd`, `setContains`, `setRemove`, `setUnion`, `setIntersect`). |
| `Std.Bench` (`bench.l`) | `@experimental` | `allocatedBytes()`: the heap bytes the current thread has allocated, for `lyric bench`'s `alloc=` column and allocation checks (docs/67 G1). Kernel trio `_kernel/`, `_kernel_jvm/`, `_kernel_native/bench_host.l` (`GC.GetAllocatedBytesForCurrentThread`, `ThreadMXBean.getCurrentThreadAllocatedBytes`, `lyric_rt_allocated_bytes`). |
| `Std.Uuid` (`uuid.l`) | `@stable` | UUID v4 generation (`newUuid`) and string round-trip. |
| `Std.Process` (`process.l`) | `@stable` | Subprocess launch and wait (`spawn`, `spawnCaptured`, `runCapture`); backed by `_kernel/process_host.l`. Long-lived piped children (`spawnPiped`, `pipedReadLine`, `pipedWriteLine`, …) are backed by `_kernel/process_piped_host.l`; `pipedReadLineWithin` (`@stable(since = "1.2")`, #7451) bounds a line read on every target without losing a line that arrives after the deadline. `pipedReadBytes`, `pipedReadBytesWithin` and `pipedWriteBytes` (`@stable(since = "1.2")`) read and write raw bytes on every target, for self-framing protocols such as LSP `Content-Length`; line and byte reads share one buffer of the child's stdout, so they may be mixed on one child without losing or reordering a byte. `Std.JsonRpc.Stdio.newContentLengthTransportOverProcess` and `newNdjsonTransportOverProcess` run the JSON-RPC framings over such a child. |
| `Std.ProcessArgs` (`process_args.l`) | `@stable` | `argvQuote`, `argvJoin`, `argvSplit`: the CommandLineToArgvW encoder/decoder every process kernel shares (`argvSplit(argvJoin(xs)) == xs`). |
| `Std.Regex` (`std/regex.l`) | `@stable` | Primary public regex API: `CompiledRegex` opaque type, `compile` / `compileWithTimeout` (throwing), `tryCompile` / `tryIsMatch` / `tryReplace` (Result-based, typed `RegexError`).  Group captures are not exposed; `Std.RegexSafe.tryMatchOne` returns the first match as a `Std.Regex.Match` record (`success`, `index`, `length`, `value`, positions in the units of the target `String`; D1736). A time-out is told from other failures by the kernel (`hostIsTimeout`), not by searching the message.  Every compiled pattern carries a 1-second match timeout by default.  **ReDoS posture — .NET**: `Regex(string, RegexOptions, TimeSpan)` in `_kernel/regex_host.l`; adversarial input throws `RegexMatchTimeoutException` instead of hanging.  **ReDoS posture — JVM**: `_kernel_jvm/regex_host.l` pairs the `java.util.regex.Pattern` with its timeout and runs each match on the calling thread over a `CharSequence` view whose reads check the deadline, panicking with a time-out message once it passes (D-progress-962).  Backed by `Std.RegexHost` (`_kernel/regex_host.l` / `_kernel_jvm/regex_host.l`).  Resolves #330. |
| `Std.RegexHost` (`_kernel/regex_host.l`) | internal | Raw BCL / JVM regex kernel boundary.  All public functions use `host*` prefix (`hostCompile`, `hostCompileWithTimeout`, `hostIsMatch`, `hostMatchOne`, `hostReplace`, `hostIsTimeout`) to avoid name-shadowing recursion in the emitter.  Used by `Std.Regex` and `Std.RegexSafe`; import directly only in stdlib kernel code. |
| `Std.RegexEngine` (`_kernel_native/regex_engine.l`) | internal | The native target's matcher (D1585): a backtracking engine with .NET's syntax and group numbering. Unsupported and rejected at compile: numbered group names, balancing groups, conditionals, class subtraction, `\G`, `\c`, named Unicode blocks. |
| `Std.RegexSafe` (`regex_safe.l`) | `@stable` | Backward-compatible Result wrappers around `Std.RegexHost` (`tryCompile`, `tryIsMatch`, `tryMatchOne`, `tryReplace`) returning `Result[T, RegexError]` where `RegexError` carries `TimedOut` / `RegexBug`; `tryMatchOne` returns a `Std.Regex.Match`.  Retained for existing callers; new code should prefer `Std.Regex` which provides the same surface with a cleaner `CompiledRegex` opaque type. |
| `Std.Random` (`_kernel/random.l`) | `@stable` | Cryptographically-seeded RNG (`randomInt`, `randomDouble`, `randomBool`); kernel-only — no `lyric-stdlib/std/random.l` shim (package opens as `Std.Random` directly from `_kernel/`). |
| `Std.Testing.Mocking` (`testing_mocking.l`) | `@experimental` | Lightweight mock-object helpers for unit tests; surface expected to grow before stabilisation. |
| `Std.BuildInfo` (`buildinfo.l`) | `@experimental` | Build-metadata `BuildInfo` record (docs/60 §9.2, M1b). The record shape (`version`/`target`/`profile`/`gitHash`/`buildTimestamp`/`features`) is not expected to change, but the value-population half — auto-injecting the well-known defines so `version`/`profile` populate on every build rather than only on the single-file dotnet `--define` path — is deferred to #5852, so it ships `@experimental` until that lands. |

### Enforcement summary

- The compiler emits **S0001** when a non-experimental `pub` function calls an `@experimental` callee in the same source file.
- `lyric public-api-diff` treats `@experimental` removals/changes as **SemVer no-ops**; only `@stable` (or unannotated) removals/changes trigger a **major-bump warning**.
- Cross-package stability (stable package importing experimental package) is a deferred follow-up that requires extending `Lyric.Verifier.Imports` to carry per-decl stability from the embedded package interface.
