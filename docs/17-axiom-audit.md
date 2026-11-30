# 17 — Axiom Audit

Every `@axiom`-annotated declaration in the Lyric standard library
kernel (`lyric-stdlib/std/_kernel/*.l`).  This document is the authoritative
list.  Each entry records:

- **What** the axiom claims (the contract it asserts without proof).
- **Why** it cannot be proved inside Lyric (the BCL gap, performance
  concern, or decidability limit).
- **What callers must uphold** — the invariants a calling package
  must establish before it can rely on the axiom's postcondition
  soundly.
- **Review status** — whether the axiom has been independently
  reviewed and is considered stable.

The proof system uses every `@axiom` declaration as a *trusted fact*;
there is no proof obligation generated for its body.  This makes
axioms the only source of unverified assumptions in a
`@proof_required` call graph.  Per
`docs/15-phase-4-proof-plan.md` §3.2:

> The axiom whitelist is the entire trust boundary between Lyric
> and the host runtime.  Every axiom must have a rationale, a reviewer,
> and a scope limit.

---

## 1. How to read this document

Kernel files use *package-level* `@axiom` annotations — a single claim
covers every `@externTarget`-declared function in that file.  The format
for each entry is:

```
### `Std.<HostPackage>` — `lyric-stdlib/std/_kernel/<file>.l`

@axiom("<claim>")

**BCL surface**: Which .NET namespaces / types are covered.
**Gap**: Why the claim cannot be proved inside Lyric.
**Caller obligation**: What the caller must ensure.
**Review**: Stable / Under review / Provisional.
```

Only files under `lyric-stdlib/std/_kernel/` may contain `@externTarget` or
`extern type` declarations (per `docs/14-native-stdlib-plan.md`
Decision F).  A new `@axiom` always goes in a new or existing kernel
file.

---

## 2. I/O

### `Std.ConsoleHost` — `lyric-stdlib/std/_kernel/console_host.l`

```
@axiom("System.Console operations and System.Threading.Tasks.TaskFactory.StartNew/Task.Wait conform to their documented .NET contracts")
```

**BCL surface**: `System.Console` (Read, Write, WriteLine, ReadLine, In, Out,
Error, OpenStandardInput), backing `Std.Console`. The stdin byte reader
(`Std.Console.readStdinWithin`, #7451) runs a blocking `Stream.Read` on its
own long-running thread (`Task.Factory.StartNew(Action,
TaskCreationOptions.LongRunning)`, #7520 review — not `Task.Run`, whose shared
thread-pool queue can delay the blocking read from even starting under pool
pressure and make a short `Task.Wait(ms)` report a spurious timeout) and
bounds the wait with `Task.Wait(int)`; the JVM twin uses a daemon platform
thread (`new Thread(Runnable)`, not a virtual thread — a blocking read on
`System.in` pins a virtual thread's carrier) and `Thread.join(long)`, which
its axiom (`java.lang.Thread`) covers.

**Gap**: Console I/O has observable side-effects and depends on process-level
shared file descriptors that cannot be modelled in first-order logic without an
I/O monad.

**Caller obligation**: None for the write path (postcondition is `Unit`).
`ReadLine` may return `null` on EOF; the kernel converts this to an empty
string.

**Review**: Stable.

---

## 3. Collections

### `Std.CollectionsHost` — `lyric-stdlib/std/_kernel/collections_host.l`

```
@axiom("System.Collections.Generic.List / Dictionary conform to their documented .NET contracts")
```

**BCL surface**: `System.Collections.Generic.List<T>` (backed by
`List[T]` in Lyric), `System.Collections.Generic.Dictionary<K,V>`
(backed by `Map[K,V]`), and `System.Collections.Generic.HashSet<T>`
(backed by `Set[T]`).

**Gap**: Mutation semantics of BCL generic collections (resizing,
rehashing, iteration invalidation, `Dictionary.TryGetValue` `out`-param
write) require heap modelling that is outside first-order scope.
Complexity guarantees (O(1) amortised) cannot be expressed as Lyric
contracts.

**Caller obligation**: The usual BCL preconditions — e.g., `i >= 0
and i < list.count` before index access.  The `requires:` on kernel
functions capture only the minimally checkable subset; callers in
`@proof_required` code must establish range bounds through the type
system or explicit contracts.

**Review**: Stable.

---

## 4. Math and parsing

### `Std.MathHost` — `lyric-stdlib/std/_kernel/math_host.l`

```
@axiom("System.Math and System.Double operations conform to their documented .NET / IEEE 754 contracts")
```

**BCL surface**: `System.Math` (abs, min, max, floor, ceiling, round,
sqrt, pow, log, sin, cos, tan, and related) and `System.Double` (NaN,
infinity, IsNaN, IsInfinity).

**Gap**: IEEE 754 floating-point semantics involve rounding modes,
NaN propagation, and underflow/overflow behaviour that are not
expressible in the decidable fragment.  Integer variants (Math.Abs on
Int) have the two's-complement overflow corner case at `Int.min` that
the prover cannot discharge without arithmetic overflow support.

**Caller obligation**: For `Math.Abs(int)`, the caller must ensure
`x > Int.min` (two's-complement overflow otherwise).  Floating-point
callers should be aware that `NaN != NaN` (IEEE semantics) and that
the prover treats `NaN` as an uninterpreted value.

**Review**: Stable.

### `Std.ParseHost` — `lyric-stdlib/std/_kernel/parse_host.l`

```
@axiom("System.Double/Boolean.TryParse conform to their documented .NET contracts")
```

**BCL surface**: `System.Double.TryParse`, `System.Boolean.TryParse` —
each invoked via the `out`-param FFI pattern.  `Int32.TryParse` /
`Int64.TryParse` are no longer routed through the kernel (pure-Lyric
int parsing in `Std.Parse` replaced them).

**Gap**: Parsing involves character-level iteration over the input
string, which is outside the decidable fragment.  The result-range
postconditions (`result.value >= Int.min` etc.) are trivially true by
type but must be axiomatised so the prover can use them downstream.

**Caller obligation**: None.  The parsing functions are total; they
return `Option[T]` (or equivalent) without throwing.

**Review**: Stable.

---

## 5. Text and encoding

### `Std.FormatHost` — `lyric-stdlib/std/_kernel/format_host.l`

```
@axiom("System.Globalization.CultureInfo and System.String/Int/Double formatting operations conform to their documented .NET contracts")
```

**BCL surface**: `String.Format` and the numeric `ToString` overloads
that accept a format specifier and a `CultureInfo`, backing the `format`
family in `Std.Core`.

**Gap**: Culture-sensitive formatting depends on locale data that
changes at runtime; the prover has no model of culture or locale.
The output type (`String`) carries no structural postcondition.

**Caller obligation**: The format string must be a compile-time
constant if the caller is in `@proof_required` code — dynamic format
strings are an unchecked invariant in the kernel (V0009 / unsafe block
required).

**Review**: Stable.

### `Std.EncodingHost` — `lyric-stdlib/std/_kernel/encoding_host.l`

```
@axiom(".NET Encoding.GetBytes and Convert.FromBase64String conform to their documented .NET contracts and return genuine byte[] arrays")
```

**BCL surface**: `System.Text.Encoding.UTF8` (static property),
`System.Text.Encoding.GetBytes(string)` (instance), and
`System.Convert.FromBase64String(string)` (static).  These three
BCL entry points are used because both the F# bootstrap and the
self-hosted MSIL emitter represent `List[Byte]` as `List<object>` at
runtime; calling `.toArray()` on that would produce `object[]`, not
`byte[]`, breaking any BCL method that expects a genuine byte array.
The externs bypass the accumulator pattern and obtain `byte[]` directly
from the BCL.  Hex encoding/decoding and UTF-8 decoding remain pure Lyric.

**Gap**: The axiom asserts only BCL contract compliance, not semantic
roundtrip properties (e.g. that `GetBytes(Decode(b)) == b`).  Those are
properties of the UTF-8 spec, not of the BCL implementation, and are
covered by the pure-Lyric validation logic in `Std.Encoding` above the
kernel boundary.

**Caller obligation**: `FromBase64String` input must be a valid standard
Base64 string (RFC 4648 §4); `Std.Encoding.tryDecodeBase64` validates
the alphabet and padding structure in pure Lyric before calling the host,
so `FormatException` should never be raised in practice.  In
`@proof_required` code, callers must establish input validity before
crossing the host boundary.

**Review**: Stable.

### `Std.CharHost` — `lyric-stdlib/std/_kernel/char_host.l`

```
@axiom("System.Char and System.Convert character operations conform to their documented .NET contracts")
```

**BCL surface**: `System.Char` (IsLetter, IsDigit, IsWhiteSpace,
IsUpper, IsLower, ToUpper, ToLower, IsHighSurrogate, IsLowSurrogate)
and `System.Convert` (ToChar), backing `Std.Char`.

**Gap**: Unicode character properties depend on Unicode table data
that is version-specific and cannot be captured in first-order contracts.

**Caller obligation**: None.  All predicates and conversions are total
on the `Char` (UTF-16 code unit) domain.

**Review**: Stable.

### `Std.UnicodeHost` — `lyric-stdlib/std/_kernel/unicode_host.l`

```
@axiom("System.Char.GetUnicodeCategory returns System.Globalization.UnicodeCategory whose underlying type is int32")
```

**BCL surface**: `System.Char.GetUnicodeCategory`, used by the
self-hosted lexer's UAX #31 XID_Start / XID_Continue classifier.

**Gap**: The BCL returns an `enum` value; Lyric sees it as an `Int`
via the underlying type.  The enumeration member values (0–29) are
part of the .NET public API but cannot be proved in Lyric without
enumerating all of Unicode.

**Caller obligation**: The caller must treat the `Int` result as one
of the 30 known category values and not as an arbitrary integer.

**Review**: Stable.

---

## 6. Storage

### `Std.FileHost` — `lyric-stdlib/std/_kernel/file_host.l`

```
@axiom("System.IO.File / Directory operations conform to their documented .NET contracts")
```

**BCL surface**: `System.IO.File` (ReadAllText, WriteAllText,
ReadAllBytes, WriteAllBytes, Exists, Delete), `System.IO.Directory`
(Exists, CreateDirectory, GetFiles, GetDirectories, Delete),
`System.IO.Path` helpers.

**Gap**: Filesystem state is observable shared mutable state;
pre/postconditions depend on OS state that the prover does not model.

**Caller obligation**: Non-empty paths (enforced by the kernel's own
`requires:` clauses).  Callers that need existence guarantees must
probe with `fileExists` / `directoryExists` first; the prover cannot
track filesystem state changes across calls.

**Review**: Stable.

### `Std.PathHost` — `lyric-stdlib/std/_kernel/path_host.l`

```
@axiom("System.IO.Path operations conform to their documented .NET contracts")
```

**BCL surface**: `System.IO.Path` (Combine, GetExtension, GetFileName,
GetDirectoryName, IsPathRooted), backing `Std.Path`.

**Gap**: Path operations depend on host OS string conventions (Windows vs.
POSIX) that the prover does not model.  The operations are pure (no filesystem
access), but the output contains host-platform separators.

**Caller obligation**: None.  All functions are total on their string inputs.

**Review**: Stable.

---

### `Std.AnnotationMetaHost` — `lyric-stdlib/std/_kernel/annotation_meta_host.l` (+ `_kernel_jvm/`, `_kernel_native/`)

```
@axiom("System.AppDomain.GetAssemblies and System.Reflection.Assembly manifest-resource enumeration conform to their documented .NET contracts")
@axiom("java.util.zip.ZipInputStream and java.lang.System.getProperty conform to their documented JVM contracts")
```

**BCL surface**: `AppDomain.CurrentDomain.GetAssemblies`,
`Assembly.IsDynamic`, `Assembly.GetManifestResourceNames` and
`Assembly.GetManifestResourceStream` read through a `StreamReader` (.NET);
`System.getProperty("java.class.path")` and a `ZipInputStream` walk of each
`.jar` entry (JVM). Backs `Std.AnnotationMeta` (#7180), which decodes the
`Lyric.AnnotationMeta` resources the compiler embeds. Only resource names and
bytes are read; no type, member or attribute is inspected. The native twin
declares no externs: it reports "unsupported" because the native backend
embeds no annotation metadata (#8524).

**Gap**: The prover does not model which assemblies or jars are loaded.

**Caller obligation**: None. Both functions are total; a class-path entry
that is not an existing `.jar` file is skipped, an unreadable or corrupt jar
fails loudly.

---

### `Std.ConfigOverrideHost` — `lyric-stdlib/std/_kernel/config_override_host.l` (+ `_kernel_jvm/`, `_kernel_native/`)

```
@axiom("System.AppDomain.SetData and GetData conform to their documented .NET contracts")
@axiom("java.lang.System.setProperty and getProperty conform to their documented JVM contracts")
```

**BCL surface**: `AppDomain.CurrentDomain.SetData` / `GetData` (.NET);
`System.setProperty` / `getProperty` (JVM). The store the compiler-emitted
`config { }` initialisers consult before the environment (D230); it is not the
environment block, so a registered value is not inherited by child processes.
Only strings are stored. The native twin declares no externs and reports
"unsupported", since the native backend lowers no config blocks (#7435).

**Caller obligation**: None. `Std.ConfigOverride` restricts keys to the
`LYRIC_CONFIG_` prefix, so the JVM system-property table cannot be written
through it.

**Review**: Stable.

---

### `Std.PluginHost` — `lyric-stdlib/std/_kernel/plugin_host.l` (+ `_kernel_jvm/`, `_kernel_native/`)

```
@axiom("System.Runtime.InteropServices.RuntimeInformation and System.OperatingSystem conform to their documented .NET contracts")
@axiom("java.lang.System.getProperty conforms to its documented JVM contract")
```

**BCL surface**: `System.OperatingSystem.IsWindows/IsMacOS/IsLinux` and
`RuntimeInformation.RuntimeIdentifier` (.NET); `System.getProperty("os.name")`
and `System.getProperty("os.arch")` (JVM), backing `Std.Plugin`'s payload
selection (D207 Decision 5). The native twin binds `lyric-rt`'s
`lyric_env_os_kind`/`lyric_env_arch_kind`.

**Gap**: The prover does not model which host the program runs on.

**Caller obligation**: None. Both functions are total and return `"other"`
for a host outside the manifest vocabulary.

**Review**: Stable.

### `Std.PluginTrustedHost` — `lyric-stdlib/std/_kernel/plugin_trusted_host.l` (+ `_kernel_jvm/`, `_kernel_native/`)

```
@axiom("System.Runtime.Loader.AssemblyLoadContext, System.Reflection and System.Threading.Monitor conform to their documented .NET contracts")
@axiom("java.net.URLClassLoader, java.util.jar.JarFile, java.lang.reflect.Method and java.util.concurrent.locks.ReentrantLock conform to their documented JVM contracts")
```

**BCL surface**: a non-collectible `AssemblyLoadContext`, the entry point's
declaring type and `MethodBase.Invoke` under a `Monitor` lock (.NET); a
parent-first `URLClassLoader`, the jar manifest's `Main-Class`,
`Method.invoke` under a `ReentrantLock` (JVM). Backs trusted in-process
plugin loading (D231, docs/69 §10). The native twin binds `lyric-rt`'s
`lyric_plugin_dl_*` (`dlopen`/`dlsym`).

**Gap**: The prover does not model loaded code; a trusted plugin runs with
the host's full authority.

**Caller obligation**: Load only plugins the grant policy marks trusted.
Load failures return `Err` and become `TrustedLoadFailed`; nothing is
unloaded.

**Review**: Stable.

---

### `Std.PluginWasmBind` — `lyric-stdlib/std/_kernel/plugin_wasm_bind.l` (+ `_kernel_native/`)

```
@axiom("lyric_wasmhost (lyric-rt/src/lyric_wasmhost.c) conforms to its contract in lyric_wasmhost.h: ids are positive, strings it returns come from lyric_wasmhost_alloc, and it returns the userdata it was given from lyric_wasmhost_close")
```

**C surface**: the `lyric_wasmhost_*` functions of `lyric-rt` (docs/69
§9.3), the in-process wasmtime embedding behind `Std.PluginWasm`: through
`@library("lyric_wasmhost")` on dotnet and the JVM (D158, with the import
callback per D229), and as plain `extern func`s bound in `lyric_rt.a` on
native. The shim loads libwasmtime 49 at run time.

**Gap**: The prover does not model the component runtime, wasmtime's
sandbox (the memory limiter, epoch interruption, the WASI p2 context) or the
JSON conversion. `lyric-rt/test/lyric_wasmhost_test.c` (also under ASan and
UBSan) and `scripts/ci/plugin-component-e2e.sh` test them.

**Caller obligation**: release every string the shim returns with
`lyric_wasmhost_free`, hand it import answers allocated with
`lyric_wasmhost_alloc`, and close each instance (which returns the kept
callback for `nativeReleaseCallback`). `Std.PluginWasm` is the only caller
and does all three.

**Review**: Stable.

---

### `Std.PluginWasmLoad` — `lyric-stdlib/std/_kernel/plugin_wasm_load.l` (+ `_kernel_jvm/`, `_kernel_native/`)

```
@axiom("System.Runtime.InteropServices.NativeLibrary.Load conforms to its documented .NET contract")
@axiom("java.lang.System.load conforms to its documented JVM contract")
```

**BCL surface**: `NativeLibrary.Load(string)` (.NET) and
`System.load(String)` (JVM), loading `liblyric_wasmhost` from
`$LYRIC_WASMHOST_LIB` before `Std.PluginWasmBind`'s binding resolves it by
name. The native twin has nothing to load (the shim is in `lyric_rt.a`).

**Gap**: The prover does not model the dynamic loader.

**Caller obligation**: None. A path that cannot be loaded is an `Err` with
the runtime's reason, never a panic.

**Review**: Stable.

---

## 7. Time

### `Std.TimeHost` — `lyric-stdlib/std/_kernel/time_host.l`

```
@axiom("System.DateTime / System.TimeSpan / System.DateTimeOffset / System.TimeZoneInfo conform to their documented .NET contracts")
```

**BCL surface**: `System.DateTime` (UtcNow, Add, AddMonths, etc.),
`System.TimeSpan` (arithmetic), `System.DateTimeOffset`
(FromUnixTimeMilliseconds, ToUnixTimeMilliseconds), `System.TimeZoneInfo`
(FindSystemTimeZoneById, ConvertTime), backing `Std.Time`.

**Gap**: Wall-clock time is an observable external input; `DateTime.UtcNow`
is non-deterministic from the prover's perspective.  Calendar arithmetic
(AddMonths, AddYears) involves month-length and leap-year rules that are
not captured in first-order arithmetic.

**Caller obligation**: `TimeZoneInfo.FindSystemTimeZoneById` may throw
if the IANA timezone database is missing on the host; in practice this
is a deployment concern, not a precondition that the prover can check.

**Review**: Stable.

---

## 8. Network

### `Std.HttpHost` — `lyric-stdlib/std/_kernel/http_host.l`

```
@axiom("System.Net.Http and System.Net.Security TLS configuration operations conform to their documented .NET contracts")
```

**BCL surface**: `System.Net.Http.HttpClient` (GetStringAsync,
PostAsync, etc.), `System.Net.Http.HttpResponseMessage`, and
`System.Net.Http.HttpClientHandler`'s TLS configuration surface
(`SslProtocols`, `ClientCertificates`,
`ServerCertificateCustomValidationCallback`) plus
`System.Security.Cryptography.X509Certificates.X509Chain`/
`X509ChainPolicy` (custom-CA trust validation, docs/61 §3.2, phase 1.2,
#5877), backing `Std.Http`.

**Gap**: Network I/O is non-deterministic; responses depend on
external state.  Cancellation tokens, timeout policy, and redirect
policy involve async state machines that are outside first-order scope.
Certificate chain validation depends on the platform trust store and
wall-clock validity windows, neither of which the prover models.

**Caller obligation**: URLs must be well-formed (BCL throws `UriFormatException`
otherwise).  In `@proof_required` code, URL construction must be
validated before the kernel call.  Callers configuring `withInsecureSkipVerify`
must understand it disables both chain and hostname verification together
(docs/61 §4).

**Review**: Stable.

---

## 9. System and process

### `Std.EnvironmentHost` — `lyric-stdlib/std/_kernel/environment_host.l`

```
@axiom("System.Environment operations conform to their documented .NET contracts")
@axiom("System.Runtime.InteropServices.RuntimeEnvironment.GetRuntimeDirectory conforms to its documented .NET contract")
```

**BCL surface**: `System.Environment` (GetEnvironmentVariable,
SetEnvironmentVariable, GetEnvironmentVariables, CurrentDirectory,
ProcessId, Exit), backing `Std.Environment`; plus
`System.Runtime.InteropServices.RuntimeEnvironment.GetRuntimeDirectory`
(returns the path of the .NET runtime directory, used by the self-hosted
CLI to locate reference assemblies for `lyric run`/`lyric build`).

**Gap**: Environment variables are observable external process state;
their values are non-deterministic at the point where the Lyric program
calls them. `SetEnvironmentVariable` mutates that same external state —
verified (#7546) to set the variable to an empty string for an empty
`value`, never to remove it, so there is no unset path through
`Std.Environment.setVar` on any target. The runtime directory is
process-stable but installation-dependent and opaque to the prover.

**Caller obligation**: None for reads. `SetEnvironmentVariable` is a
process-wide, cross-thread-visible side effect the prover cannot order
against concurrent readers. `Environment.Exit` terminates the process; it
is a non-returning call that the prover treats as unreachable beyond the
call site.

**Review**: Stable.

### `Std.ProcessHost` — `lyric-stdlib/std/_kernel/process_host.l`

```
@axiom("System.Diagnostics.Process conforms to its documented .NET contracts")
```

**BCL surface**: `System.Diagnostics.Process` (Start, WaitForExit,
ExitCode, Kill), backing `Std.Process`.

**Gap**: Child-process lifecycle (exit code, stdio redirection, signal
handling) is OS-observable state that the prover cannot model.  Spawn
failure (`Process.Start` returning `null` or throwing) is a runtime
error the prover cannot predict.

**Caller obligation**: `fileName` must be a non-empty, accessible
executable path.  The kernel has no `requires:` for existence; the
wrapper (`Std.Process`) converts OS-level failures to a `Result` type.

**Review**: Stable.

### `Std.ProcessCaptureHost` — `lyric-stdlib/std/_kernel/process_capture_host.l`

```
@axiom("System.Diagnostics.Process piped stdout/stderr capture")
```

**BCL surface**: `Std.ProcessCaptureHost.runCapture` — spawns a child
process, writes a single payload to its stdin, and returns the combined
stdout + stderr text.  Used by `Lyric.Verifier` to invoke z3/cvc5.

**Gap**: Child-process lifecycle (spawn, I/O redirection, exit) involves OS
state that cannot be modelled in first-order logic.  Spawn failure and I/O
errors are converted to empty-string returns at the kernel boundary.

**Caller obligation**: `executable` must be a valid path on the host system.
The verifier pre-checks this; application code should not use this module.

**Review**: Stable.

### `Std.ProcessPipedHost` — `lyric-stdlib/std/_kernel/process_piped_host.l`

```
@axiom("System.Diagnostics.Process piped stdin/stdout and System.Threading.Tasks.TaskFactory.StartNew/Task.Wait conform to their documented .NET contracts")
```

**BCL surface**: `Std.ProcessPipedHost` — spawns a child process with
redirected stdin/stdout and holds it open for interactive line-oriented
exchange (`spawnPiped` / `pipedWriteLine` / `pipedReadLine` /
`pipedCloseStdin` / `pipedKill` / `pipedWaitExit`).  Backs
`Std.Process.spawnPiped`, used by `lyric-mcp`'s stdio client transport
(docs/62 §5.2).  The JVM twin (`_kernel_jvm/process_piped_host.l`,
`java.lang.ProcessBuilder` + `java.lang.Process`) carries the analogous
claim; its read path was unreliable (spurious immediate EOF or unbounded
blocking against a live child) until fixed in #6135 via a byte-level
`available()`-polled rewrite — verified against a real `cat` subprocess
(`lyric-compiler/jvm/piped_process_jvm_main.l`).  The bounded read
`pipedReadLineWithin` (#7451) runs `StreamReader.ReadLine` on its own
long-running thread (`Task.Factory.StartNew(Action,
TaskCreationOptions.LongRunning)`, #7520 review — not `Task.Run`, for the same
thread-pool-starvation reason `Std.ConsoleHost` above avoids it) and waits
with `Task.Wait(int)`; a read that times out stays outstanding on the
handle and the next read joins it. The JVM twin checks the deadline against
`System.nanoTime()` (monotonic, #7520 review — not `System.currentTimeMillis()`,
which is wall-clock and subject to NTP steps/clock changes) every
non-sleeping iteration of its polling loop, and the native twin `poll(2)`s
the pipe (`lyric_process_piped_read_line_within`) against
`lyric_monotonic_nanos()`.

**Gap**: Long-lived child-process lifecycle and blocking pipe I/O involve
OS state that cannot be modelled in first-order logic.  Spawn and I/O
failures surface as `Result` errors at the kernel boundary.

**Caller obligation**: `executable` must be a valid path on the host
system; callers must not interleave concurrent reads on one handle and
must close or kill the child when done (handles are not reclaimed by GC).

**Review**: Stable.

### `Std.VerifierEnvHost` — `lyric-stdlib/std/_kernel/verifier_env_host.l`

```
@axiom("System.Environment.GetEnvironmentVariable with null → empty-string safety")
```

**BCL surface**: `Lyric.Emitter.VerifierEnv.getEnv` (a shim that converts
`null` to `""`) and `System.OperatingSystem.IsWindows`.

**Gap**: Environment variables are observable non-deterministic process state.
`IsWindows` is a platform intrinsic; the prover does not model platform.

**Caller obligation**: Callers must not rely on the value of any specific
environment variable being present or stable.

**Review**: Stable.

---

### `Std.FfiHost` — `lyric-stdlib/std/_kernel/ffi_host.l`

```
@axiom("malloc(3) and free(3) conform to their C standard contracts")
```

**C surface**: `malloc` and `free` from the platform C library, bound with
`@library("c")` (D158): P/Invoke on .NET, a Foreign Function & Memory
downcall on the JVM, a direct call on native. Backs `Std.Ffi.allocate` /
`release` and the C strings built on them (D161). `Std.Ffi.allocate`
checks for a null result itself, so the axiom relies only on `malloc`
returning null or a block of at least the requested size, and on `free`
accepting a pointer `malloc` returned (or null) exactly once.

**Review**: Stable.

---

## 10. Serialization

### `Std.JsonHost` — `lyric-stdlib/std/_kernel/json_host.l`

```
@axiom("System.Text.Json operations conform to their documented .NET contracts")
```

**BCL surface**: `System.Text.Json.JsonSerializer` (Serialize,
Deserialize) and related types, backing the `@generate(Json)` source-gen
in `Std.Json`.

**Gap**: JSON serialization involves reflection (for the BCL-side codegen
path) and string-based encoding that is outside first-order scope.
The `@generate(Json)` compile-time path generates type-specific code
and does not use runtime reflection; the axiom covers the kernel FFI
layer regardless.

**Caller obligation**: Input to `Deserialize` must be valid JSON; the
BCL throws `JsonException` on malformed input.  `Std.Json.fromJson`
wraps this in a `Result`; in `@proof_required` code, callers must
not assume the `Result.value` is a specific Lyric value without an
explicit postcondition.

**Review**: Stable.

---

## 11. Identity

### `Std.UuidHost` — `lyric-stdlib/std/_kernel/uuid_host.l`

```
@axiom("System.Guid conforms to its documented .NET contract")
```

**BCL surface**: `System.Guid` (NewGuid, Empty, ToString, Parse,
TryParse), backing `Std.Uuid`.

**Gap**: `Guid.NewGuid()` uniqueness is a probabilistic property;
the prover cannot reason about randomness.  The `!= empty`
postcondition is the weakest useful claim that can be axiomatised
without a randomness model.

**Caller obligation**: If the caller needs identity guarantees
(two calls produce distinct values), that cannot be established
through this axiom alone and must be handled architecturally (e.g.,
storing and comparing IDs in a repository with a unique constraint).

**Review**: Provisional.  The V4 UUID collision probability is
negligible in practice but not zero; a stronger model is tracked in
`docs/06-open-questions.md`.

---

## 12. Logging

### `Std.LogHost` — `lyric-stdlib/std/_kernel/log_host.l`

```
@axiom("Host logging writes diagnostic messages according to its configured sinks")
```

**BCL surface**: The host logging abstraction (Microsoft.Extensions.Logging
or equivalent) used by `Std.Log`.

**Gap**: Logging is I/O with observable side-effects (writes to sinks,
structured log records, rate limiting).  The configured sinks are a
runtime deployment concern that cannot be modelled in first-order logic.

**Caller obligation**: None.  Log calls are fire-and-forget; the
postcondition is `Unit`.  Structured log fields must not contain
`null` in the underlying BCL sense — the kernel converts `Option[String]`
to a safe representation before dispatch.

**Review**: Stable.

---

## 13. Randomness

### `Std.RandomHost` — `lyric-stdlib/std/_kernel/random_host.l`

```
@axiom("System.Random conforms to its documented .NET contracts; the Shared property returns a thread-safe shared instance (documented since .NET 6)")
```

**BCL surface**: `System.Random` (Shared, constructor, Next, NextInt64,
NextDouble), backing `Std.Random`.

**Gap**: PRNG output is modelled as non-deterministic from the prover's
perspective.  Thread-safety of the shared instance depends on documented BCL
behaviour that cannot be proved inside Lyric.

**Caller obligation**: Callers must not use `Std.Random` for security-sensitive
values (token generation, key material, nonces).  Use `Std.SecureRandom`
instead.

**Review**: Stable.

---

## 14. Cryptography

### `Std.SecureRandomHost` — `lyric-stdlib/std/_kernel/secure_random_host.l`

```
@axiom("System.Security.Cryptography.RandomNumberGenerator conforms to its documented .NET contracts and produces cryptographically strong output")
```

**BCL surface**: `System.Security.Cryptography.RandomNumberGenerator`
(GetInt32 overloads, GetBytes), backing `Std.SecureRandom`.

**Gap**: CSPRNG output is by design non-deterministic and depends on OS entropy
state.  Cryptographic strength is a probabilistic claim that the prover cannot
discharge.

**Caller obligation**: None.  All static methods are total and return fresh
values from the OS CSPRNG on every call.

**Review**: Stable.

### `Std.HashHost` — `lyric-stdlib/std/_kernel/hash_host.l`

```
@axiom("System.Security.Cryptography.SHA1.HashData + System.Security.Cryptography.SHA256.HashData + System.Security.Cryptography.SHA512.HashData + System.Convert.ToHexString conform to documented .NET semantics and are pure functions of their input; SHA512.HashData(Stream) over System.IO.File.OpenRead digests the file's current contents")
```

**BCL surface**: `System.Security.Cryptography.SHA1.HashData`,
`SHA256.HashData`, `SHA512.HashData` (the `byte[]` and `Stream` overloads),
`System.IO.File.OpenRead`, and `System.Convert.ToHexString`. Composed by
`Std.Hash.sha1OfBytes`, `sha256OfBytes`, `sha512OfBytes` and `sha512OfFile`
into public helpers. The JVM twin (`_kernel_jvm/hash_host.l`) uses
`java.security.MessageDigest`, streaming files through `update` over
`FileInputStream.readNBytes` chunks.

**Gap**: SHA-1, SHA-256 and SHA-512 are deterministic cryptographic hashes
whose output is keyed on the entire input; the prover cannot model the
underlying algorithms, but the byte-array primitives are documented as pure
(no observable side effects, no hidden state). The file digest reads the
file system and is not pure: it reflects the file's contents at read time
and throws when the file cannot be opened or read.

**Caller obligation**: None for the byte-array helpers, which are total on
their inputs. `Std.Hash.sha512OfFile` converts a read failure into `Err`.

**Review**: Stable.

---

### `Std.StringHost` — `lyric-stdlib/std/_kernel/string_host.l`, `lyric-stdlib/std/_kernel_jvm/string_host.l`

```
@axiom("System.Text.StringBuilder, String.IndexOf(string, int, StringComparison), String.CompareOrdinal(string, string) and String.get_Chars(int) conform to their documented .NET contracts")
@axiom("java.lang.StringBuilder, String.indexOf(String, int) and String.compareTo(String) conform to their documented JVM contracts")
```

**Host surface**: `System.Text.StringBuilder` (constructor, `Append(string)`,
`Append(char)`, `ToString`), `String.IndexOf(string, int,
StringComparison.Ordinal)`, `String.CompareOrdinal(string, string)` and
`String.get_Chars(int)` (`hostCodeUnitAt`, the raw UTF-16 code unit behind
`Std.String.codeUnitAt`/`codePointAt`, D-progress-1006) on .NET;
`java.lang.StringBuilder` (constructor, `append(String)`,
`append(char)`, `toString`), `String.indexOf(String, int)` and
`String.compareTo(String)` on the JVM. The native twin binds
`lyric_string_concat_list` / `lyric_string_index_of_from` /
`lyric_string_ascii_case_compare` / `lyric_string_cmp`, covered by the
`lyric-rt` C unit tests. On the JVM and native, `hostCodeUnitAt` is the
built-in `s.codeUnitAt(i)` (`String.charAt` / `lyric_string_byte_at`), so it
adds no host surface there.

**Gap**: the axiom assumes the builder's result is the in-order
concatenation of every appended piece and that the search and comparison
are ordinal (code-unit exact; byte order on native, which equals code-point
order for UTF-8). Neither is modelled by the prover; the public wrappers'
`requires:` clauses (`0 <= from <= s.length`) are the only checked
obligations.

**Review**: Stable.

---

### `Std.BenchHost` — `lyric-stdlib/std/_kernel/bench_host.l`, `lyric-stdlib/std/_kernel_jvm/bench_host.l`

```
@axiom("System.GC.GetAllocatedBytesForCurrentThread conforms to its documented .NET contract")
@axiom("com.sun.management.ThreadMXBean.getCurrentThreadAllocatedBytes conforms to its documented JDK contract")
```

**Host surface**: `System.GC.GetAllocatedBytesForCurrentThread()` on .NET;
`java.lang.management.ManagementFactory.getThreadMXBean()` and
`com.sun.management.ThreadMXBean.getCurrentThreadAllocatedBytes()` on the
JVM. The native twin binds `lyric_rt_allocated_bytes`, the per-thread total
`lyric_alloc` keeps, covered by the `lyric-rt` C unit tests.

**Gap**: the axiom assumes the counter is the current thread's cumulative
heap allocation and never decreases. The JVM bean is HotSpot's extension
interface; a JVM without it fails the cast at the call, not silently. The
prover models nothing here: `Std.Bench.allocatedBytes` has no contract.

**Caller obligation**: None. The value is a measurement for benchmarks and
allocation checks, not an input to program logic.

**Review**: Stable.

---

## 14a. Pattern matching

### `Std.RegexHost` — `lyric-stdlib/std/_kernel/regex_host.l`

```
@axiom("System.Text.RegularExpressions.Regex / .Match conform to their documented .NET contracts")
```

**BCL surface**: `System.Text.RegularExpressions.Regex` (constructor,
`IsMatch`, `Match`, `Replace`) and `System.Text.RegularExpressions.Match`
(`Success`, `Value`, `Groups`).  Every compiled pattern carries a
1-second match timeout (via the `Regex(string, RegexOptions, TimeSpan)`
overload) so catastrophic backtracking surfaces as
`RegexMatchTimeoutException` rather than hanging.

**Gap**: Regex matching is a string-level computation that cannot be
characterised in first-order logic without a string theory; the
`requires:` clauses checked at the kernel boundary cover only minimal
range invariants.  Catastrophic-backtracking patterns are mitigated
by a runtime timeout, but the timeout itself is observed behaviour
the prover cannot model.

**Caller obligation**: Pattern strings must be valid .NET regex syntax;
the kernel catches `ArgumentException` from `Regex.Compile` and
surfaces it as a typed `Result.Err`.  Callers in `@proof_required`
code must not rely on the regex's effect on specific input shapes —
that is outside the prover's first-order scope.

**Review**: Stable.

---

## 14b. Test mocking

### `Std.Testing.Mocking` — `lyric-stdlib/std/_kernel/testing_mocking.l`

```
@axiom("Lyric.Stdlib.StubCounter / .StubCounterHost are an opaque counter the host owns; semantics are make / get / increment with monotonic non-negative integer state")
```

**BCL surface**: `Lyric.Stdlib.StubCounter` (opaque) and
`Lyric.Stdlib.StubCounterHost` (static helpers).  Counter creation,
read, and increment are the only operations.  Backs the
`@stubbable`-synthesised stub records used by `Std.Testing`.

**Gap**: The opaque counter is host-allocated; its identity and
monotonic-increment behaviour are runtime invariants the prover
cannot reason about.  Counter state survives across calls within a
test, which is exactly the property tests rely on.

**Caller obligation**: Callers must obtain a counter via
`makeStubCounter` before reading or incrementing it; passing an
uninitialised counter value is undefined behaviour at the host
boundary (the kernel does not validate the handle).  Production code
must not import this module — its purpose is restricted to tests via
`Std.Testing`.

**Review**: Stable.

---

## 15. JVM stdlib kernel boundary

These entries are in `lyric-stdlib/std/_kernel/` and are JVM-target only.
They count toward the shared extern cap (D038 Decision F) because they live
in the same `_kernel/` directory as the .NET entries.

### `Std.Jvm` — `lyric-stdlib/std/_kernel/jvm.l`

```
@axiom("Std.Jvm provides JVM-target escape hatches for interoperating with
        Java exception semantics per docs/31-maven-linking.md Q-J012")
```

**BCL surface** (JVM): Java `try-catch` semantics via the JVM emitter's
`tryCatch` codegen hook.

**Gap**: Java checked-exception semantics are not part of the Lyric type
system.  The JVM emitter inserts the `try-catch` at the bytecode level;
the prover cannot reason about it.

**Caller obligation**: Callers must handle both `Ok` and `Err` arms —
`Error` subclasses propagate as unrecoverable JVM errors and are not caught.

**Review**: Provisional (Phase 6).

### `Std.JvmExceptionHost` — `lyric-stdlib/std/_kernel/jvm_exception.l`

```
@axiom("java.lang.Exception is the Java checked-exception root;
        JvmException wraps it for Lyric callers at the FFI boundary
        per docs/31-maven-linking.md §5")
```

**BCL surface** (JVM): `java.lang.Exception` as the supertype for all checked
exceptions; `JvmException` is the Lyric opaque wrapper.

**Gap**: Java exception hierarchies are a runtime property; the prover cannot
model Java checked-exception resolution.

**Caller obligation**: Use `Std.Jvm.tryCatch` to catch `JvmException`; do not
use this module directly in application code.

**Review**: Provisional (Phase 6).

### `Std.<HostPackage>` — `lyric-stdlib/std/_kernel_jvm/*.l` (`@cfg(feature = "jvm")`)

The directory `lyric-stdlib/std/_kernel_jvm/` mirrors `_kernel/` for the
JVM target — each file selects a Java BCL extern surface that the
`@cfg(feature = "jvm")` predicate routes to when compiling
`--target jvm`.  20 files currently carry `@axiom(...)` annotations
covering operations on `java.lang.{String,Math,Character,System}`,
`java.util.{ArrayList,HashMap,Random,UUID,regex.Pattern,concurrent.ConcurrentHashMap}`,
`java.io.{File,FileInputStream,FileOutputStream,Files}`,
`java.net.{URI,http.HttpClient}`,
`javax.net.ssl.{SSLContext,SSLParameters,TrustManagerFactory,KeyManagerFactory}`,
`java.nio.charset.StandardCharsets`,
`java.security.{MessageDigest,SecureRandom,KeyStore,cert.*}`,
`java.lang.reflect.{Method,Array,Proxy,InvocationHandler}` (the
array-argument/null-literal reflection bridge `_kernel_jvm/http_host.l`'s
TLS wiring needs — module header),
`java.time.{Instant,Duration,LocalDateTime,ZoneId}`, and the helper
classes under `lyric.stdlib.jvm.*` (typed wrappers over the underlying
JDK surfaces, mirroring `Std.<X>Host` on the .NET side).

Every per-file axiom string is recorded verbatim in §19 below — the
machine-checked baseline.  CI keeps the baseline aligned with the
kernel files via `scripts/audit-axioms.sh`.  Each axiom asserts that
the named JDK / `lyric.stdlib.jvm.*` surface conforms to its
documented JVM contract; the corresponding `Caller obligation`
mirrors its .NET twin one row up in §2–14 (e.g. the JVM
`Std.CharHost` axiom inherits the same Unicode-Char invariants
documented for the .NET `Std.CharHost`).

**Review**: Provisional (per-file Caller-obligation prose tracks the
JVM-target Phase 6 work; the BCL claim itself is asserted in code
today and machine-checked in §19).

---

## 16. `lyric-otel` library kernel boundary

These axioms appear in the `lyric-otel` library's kernel files and
follow the same extern-boundary pattern as `lyric-stdlib/std/_kernel/`.
They assert that the named CLR / JVM namespaces are present in the
runtime and expose the functions declared in the `extern package` block.
All are provisional pending weaver integration.

### 16.1. .NET kernel (`OTel.Kernel.Net`, `@cfg(feature = "dotnet")`)

| Claim | `@axiom` argument | Status |
|---|---|---|
| `System.Diagnostics.ActivitySource.StartActivity` is callable | `"System.Diagnostics"` | Provisional |
| `System.Diagnostics.Metrics.Meter` counter/histogram are callable | `"System.Diagnostics.Metrics"` | Provisional |

### 16.2. JVM kernel (`OTel.Kernel.Jvm`, `@cfg(feature = "jvm")`, Phase 6)

| Claim | `@axiom` argument | Status |
|---|---|---|
| `io.opentelemetry.api.trace.Tracer` is accessible | `"io.opentelemetry.api.trace"` | Provisional (Phase 6) |
| `io.opentelemetry.api.metrics.Meter` is accessible | `"io.opentelemetry.api.metrics"` | Provisional (Phase 6) |

---

## 17. How to add a new axiom

1. Identify the appropriate `lyric-stdlib/std/_kernel/<module>.l` file.  If no
   existing file covers the BCL surface, create a new one following the
   kernel file template (package-level `@axiom`, single-concern extern
   boundary, `Internal: only Std.<X> should import this` comment).
2. Add the `@externTarget` function(s) with any checkable `requires:` /
   `ensures:` clauses the BCL specification supports.
3. Annotate the **package** with `@axiom("<claim>")` if the file is new,
   or extend the existing axiom's claim string if the gap is the same.
4. Add an entry to this document in the appropriate section, following the
   template in §1.
5. Submit the entry for review.  The decision log entry
   (`docs/03-decision-log.md`) records the reviewer's sign-off.
6. The `lyric public-api-diff` tool includes `@axiom` declarations
   in its diff output; removing or weakening an axiom's `ensures:`
   is a semver-breaking change.

---

## 18. Axiom count by kernel package

### .NET kernel (`lyric-stdlib/std/_kernel/`)

| Kernel package           | File                         | Stable | Provisional |
|--------------------------|------------------------------|--------|-------------|
| `Std.ConsoleHost`        | `console_host.l`             | 1      | 0           |
| `Std.CollectionsHost`    | `collections_host.l`         | 1      | 0           |
| `Std.MathHost`           | `math_host.l`                | 1      | 0           |
| `Std.ParseHost`          | `parse_host.l`               | 1      | 0           |
| `Std.FormatHost`         | `format_host.l`              | 1      | 0           |
| `Std.EncodingHost`       | `encoding_host.l`            | 1      | 0           |
| `Std.CharHost`           | `char_host.l`                | 1      | 0           |
| `Std.UnicodeHost`        | `unicode_host.l`             | 1      | 0           |
| `Std.FileHost`           | `file_host.l`                | 1      | 0           |
| `Std.PathHost`           | `path_host.l`                | 1      | 0           |
| `Std.PluginHost`         | `plugin_host.l`              | 1      | 0           |
| `Std.PluginTrustedHost`  | `plugin_trusted_host.l`      | 1      | 0           |
| `Std.TimeHost`           | `time_host.l`                | 1      | 0           |
| `Std.HttpHost`           | `http_host.l`                | 1      | 0           |
| `Std.EnvironmentHost`    | `environment_host.l`         | 3      | 0           |
| `Std.ProcessHost`        | `process_host.l`             | 1      | 0           |
| `Std.ProcessCaptureHost` | `process_capture_host.l`     | 1      | 0           |
| `Std.ProcessPipedHost`   | `process_piped_host.l`       | 1      | 0           |
| `Std.JsonHost`           | `json_host.l`                | 1      | 0           |
| `Std.UuidHost`           | `uuid_host.l`                | 1      | 0           |
| `Std.RandomHost`         | `random_host.l`              | 1      | 0           |
| `Std.SecureRandomHost`   | `secure_random_host.l`       | 1      | 0           |
| `Std.HashHost`           | `hash_host.l`                | 1      | 0           |
| `Std.RegexHost`          | `regex_host.l`               | 1      | 0           |
| `Std.StringHost`         | `string_host.l`              | 1      | 0           |
| `Std.TlsHost`            | `tls_host.l`                 | 1      | 0           |
| `Std.TcpHost`            | `tcp_host.l`                 | 1      | 0           |
| `Std.HttpServerHost`     | `http_server_host.l`         | 1      | 0           |
| `Std.Jvm`                | `jvm.l`                      | 0      | 1           |
| `Std.JvmExceptionHost`   | `jvm_exception.l`            | 0      | 1           |
| `Std.Task`               | `task.l`                     | 6      | 0           |
| `Std.FfiHost`            | `ffi_host.l`                 | 1      | 0           |
| `Std.BenchHost`          | `bench_host.l`               | 1      | 0           |
| `Std.AnnotationMetaHost` | `annotation_meta_host.l`     | 1      | 0           |
| `Std.ConfigOverrideHost` | `config_override_host.l`     | 1      | 0           |
| `Std.PluginWasmBind`     | `plugin_wasm_bind.l`         | 1      | 0           |
| `Std.PluginWasmLoad`     | `plugin_wasm_load.l`         | 1      | 0           |
| **Total**                |                              | **42** | **2**       |

### JVM kernel (`lyric-stdlib/std/_kernel_jvm/`)

The counts below match the `@axiom("...")` annotations actually present in
`lyric-stdlib/std/_kernel_jvm/*.l` and are kept in sync with the
audit-lint script (`scripts/audit-axioms.sh`); per-file axiom strings are
recorded in the §19 baseline.

| Kernel package           | File                         | Stable | Provisional |
|--------------------------|------------------------------|--------|-------------|
| `Std.CharHost`           | `char_host.l`                | 1      | 0           |
| `Std.CollectionsHost`    | `collections_host.l`         | 1      | 0           |
| `Std.ConsoleHost`        | `console_host.l`             | 1      | 0           |
| `Std.EncodingHost`       | `encoding_host.l`            | 1      | 0           |
| `Std.EnvironmentHost`    | `environment_host.l`         | 1      | 0           |
| `Std.FileHost`           | `file_host.l`                | 1      | 0           |
| `Std.FormatHost`         | `format_host.l`              | 1      | 0           |
| `Std.HashHost`           | `hash_host.l`                | 1      | 0           |
| `Std.HttpHost`           | `http_host.l`                | 1      | 0           |
| `Std.HttpServerHost`     | `http_server_host.l`         | 1      | 0           |
| `Std.MathHost`           | `math_host.l`                | 1      | 0           |
| `Std.ParseHost`          | `parse_host.l`               | 1      | 0           |
| `Std.PathHost`           | `path_host.l`                | 1      | 0           |
| `Std.PluginHost`         | `plugin_host.l`              | 1      | 0           |
| `Std.PluginTrustedHost`  | `plugin_trusted_host.l`      | 1      | 0           |
| `Std.ProcessHost`        | `process_host.l`             | 1      | 0           |
| `Std.ProcessCaptureHost` | `process_capture_host.l`     | 1      | 0           |
| `Std.ProcessPipedHost`   | `process_piped_host.l`       | 1      | 0           |
| `Std.RandomHost`         | `random_host.l`              | 1      | 0           |
| `Std.SecureRandomHost`   | `secure_random_host.l`       | 1      | 0           |
| `Std.TcpHost`            | `tcp_host.l`                 | 1      | 0           |
| `Std.TimeHost`           | `time_host.l`                | 1      | 0           |
| `Std.TlsClientContext`   | `tls_client_context.l`       | 1      | 0           |
| `Std.TlsHost`            | `tls_host.l`                 | 1      | 0           |
| `Std.TlsServerContext`   | `tls_server_context.l`       | 1      | 0           |
| `Std.UnicodeHost`        | `unicode_host.l`             | 1      | 0           |
| `Std.UuidHost`           | `uuid_host.l`                | 1      | 0           |
| `Std.RegexHost`          | `regex_host.l`               | 1      | 0           |
| `Std.StringHost`         | `string_host.l`              | 1      | 0           |
| `Std.BenchHost`          | `bench_host.l`               | 1      | 0           |
| `Std.AnnotationMetaHost` | `annotation_meta_host.l`     | 1      | 0           |
| `Std.ConfigOverrideHost` | `config_override_host.l`     | 1      | 0           |
| `Std.PluginWasmLoad`     | `plugin_wasm_load.l`         | 1      | 0           |
| `Std.Task`               | `task.l`                     | 1      | 0           |
| **Total**                |                              | **34** | **0**       |

### Combined total

.NET (36 stable + 2 provisional = 38) + JVM (31 stable + 0 provisional =
31) = **69** `@axiom` annotations covering the entire extern boundary
across both targets.  `Std.PluginWasmBind` (docs/69 §9.3) binds the
in-process wasm host `lyric_wasmhost` through `@library`, so like
`Std.FfiHost` its one file lowers on dotnet and the JVM and is counted once,
in the .NET table; `Std.PluginWasmLoad` has a .NET and a JVM twin.  `Std.FfiHost` (D161) binds the C library's `malloc`
and `free` through `@library("c")`; it has no `_kernel_jvm/` or
`_kernel_native/` twin because the one file lowers on every target (D158),
so it is counted once, in the .NET table.  `Std.BenchHost` (both targets)
joined the boundary with `Std.Bench.allocatedBytes` (docs/67 G1): the
current thread's allocation counter, `GC.GetAllocatedBytesForCurrentThread`
on .NET and `com.sun.management.ThreadMXBean.getCurrentThreadAllocatedBytes`
on the JVM (its native twin is a `lyric_rt` symbol, outside this audit).  `Std.StringHost` (both targets) joined the boundary
with `Std.String.StringBuilder` and `indexOfFrom` (#7257, #7258).  `Std.TlsHost` (both targets) joined the boundary
with the `Std.Tls` PEM certificate/key loading module (docs/61 phase 1,
epic #5874).  The JVM `Std.HttpHost` axiom was re-scoped from the
retired phantom `lyric.stdlib.jvm.HttpClientHost` shim to the real
`java.net.http.HttpClient` boundary.  The JVM `Std.HttpServer` kernel over
`com.sun.net.httpserver.HttpServer`, which carried an axiom, is deleted (D789,
docs/73 S4): the shared server driver (`std/http_server.l`, read by dotnet
and the JVM) has no extern of its own (D788) and its threads, locks and
semaphores come from `Std.HttpServerHost`, whose axiom covers them.  Its one
axiom, which sits outside the audited kernel tree since the driver moved to
`std/http_server.l` (D790) and so is not in the tables below, backs
`@sendable` on `HttpListener` (D404): the listener's mutable state is touched
only under its guard mutex, so a task may be handed the listener.  The
JVM `Std.HttpHost` axiom widened again in phase 1.3 (#5878, docs/61 §3.2)
to cover client TLS configuration: `javax.net.ssl.{SSLContext,
SSLParameters, TrustManagerFactory, KeyManagerFactory}`,
`java.security.KeyStore`, and the `java.lang.reflect.{Method, Array,
Proxy, InvocationHandler}` bridge that constructs/reads the
reference-typed Java arrays (`Certificate[]`, `TrustManager[]`,
`String[]`, `Class[]`) the JVM auto-FFI cannot pass as call arguments —
see `_kernel_jvm/http_host.l`'s module header for the full rationale.

Note: the old `std.bcl.*` entries from the M4.3 baseline (11 axioms in 6
modules) were the conceptual design-doc predecessors of the current
kernel axioms.  The kernel refactor (D-progress-140 and surrounding
entries) moved every BCL extern to `lyric-stdlib/std/_kernel/`, replacing
per-function `@axiom` annotations with package-level annotations that
cover the entire extern boundary of each kernel file.  The axiom count
grew from 11 (M4.3 baseline) → 16 (after D-progress-140) → 22 + 2 JVM
→ 25 + 22 + 2 → 27 + 23 + 2 → 26 + 23 + 2 → 24 + 23 + 2 → 23 + 22 + 2 (current) as additional BCL surfaces
were added (Console, Path, ProcessCapture, VerifierEnv, Random, SecureRandom,
Hash, Regex/RegexHost) and the JVM target boundary was brought under the
same audit framework, the JVM kernel gaining its own SHA-512 `Std.HashHost`.
The `Std.Testing.Mocking` kernel axiom was retired when `StubCounter` became a
native `protected type` (D-progress-123); its stale extern-host kernel file was
deleted in D-progress-467.

## 19. Machine-checked axiom baseline

Regenerated by `scripts/audit-axioms.sh --update`.  CI fails whenever this
baseline diverges from the actual `@axiom(...)` annotations in
`lyric-stdlib/std/_kernel*/*.l`, so each production-side change must land
in lockstep with this table.

The `Platform` column is the cfg-routed target boundary the axiom applies
to.  The `Axiom` column is the verbatim string passed to `@axiom(...)`,
with `\` line continuations and surrounding whitespace folded into single
spaces; consult the kernel file itself for the unfolded source.

<!-- BEGIN AXIOM BASELINE -->

| Platform | Package | File | Axiom |
|---|---|---|---|
| `dotnet` | `Std.AnnotationMetaHost` | `annotation_meta_host.l` | System.AppDomain.GetAssemblies and System.Reflection.Assembly manifest-resource enumeration conform to their documented .NET contracts |
| `dotnet` | `Std.BenchHost` | `bench_host.l` | System.GC.GetAllocatedBytesForCurrentThread conforms to its documented .NET contract |
| `dotnet` | `Std.CharHost` | `char_host.l` | System.Char and System.Convert character operations conform to their documented .NET contracts |
| `dotnet` | `Std.CollectionsHost` | `collections_host.l` | System.Collections.Generic.List / Dictionary conform to their documented .NET contracts |
| `dotnet` | `Std.ConfigOverrideHost` | `config_override_host.l` | System.AppDomain.SetData and GetData conform to their documented .NET contracts |
| `dotnet` | `Std.ConsoleHost` | `console_host.l` | System.Console operations and System.Threading.Tasks.TaskFactory.StartNew/Task.Wait conform to their documented .NET contracts |
| `dotnet` | `Std.EncodingHost` | `encoding_host.l` | .NET Encoding.GetBytes and Convert.FromBase64String conform to their documented .NET contracts and return genuine byte[] arrays |
| `dotnet` | `Std.EnvironmentHost` | `environment_host.l` | System.Environment operations conform to their documented .NET contracts |
| `dotnet` | `Std.EnvironmentHost` | `environment_host.l` | System.Runtime.InteropServices.RuntimeEnvironment.GetRuntimeDirectory conforms to its documented .NET contract |
| `dotnet` | `Std.EnvironmentHost` | `environment_host.l` | System.Runtime.InteropServices.RuntimeInformation.RuntimeIdentifier conforms to its documented .NET contract |
| `dotnet` | `Std.FfiHost` | `ffi_host.l` | malloc(3) and free(3) conform to their C standard contracts |
| `dotnet` | `Std.FileHost` | `file_host.l` | System.IO.File / Directory operations conform to their documented .NET contracts |
| `dotnet` | `Std.FormatHost` | `format_host.l` | System.Globalization.CultureInfo and System.String/Int/Double formatting operations conform to their documented .NET contracts |
| `dotnet` | `Std.HashHost` | `hash_host.l` | System.Security.Cryptography.SHA1.HashData + System.Security.Cryptography.SHA256.HashData + System.Security.Cryptography.SHA512.HashData + System.Convert.ToHexString conform to documented .NET semantics and are pure functions of their input; SHA512.HashData(Stream) over System.IO.File.OpenRead digests the file's current contents |
| `dotnet` | `Std.HttpHost` | `http_host.l` | System.Net.Http and System.Net.Security TLS configuration operations conform to their documented .NET contracts |
| `dotnet` | `Std.HttpServerHost` | `http_server_host.l` | System.Threading.Tasks.Task.Run, System.Threading.Monitor, System.Threading.ThreadPool.SetMinThreads and System.Threading.SemaphoreSlim operations conform to their documented .NET contracts |
| `dotnet` | `Std.JsonHost` | `json_host.l` | System.Text.Json operations conform to their documented .NET contracts |
| `dotnet` | `Std.Jvm` | `jvm.l` | Std.Jvm provides JVM-target escape hatches for interoperating with Java exception semantics per docs/31-maven-linking.md Q-J012 |
| `dotnet` | `Std.JvmExceptionHost` | `jvm_exception.l` | java.lang.Exception is the Java checked-exception root; \n JvmException wraps it for Lyric callers at the FFI boundary \n per docs/31-maven-linking.md §5 |
| `dotnet` | `Std.MathHost` | `math_host.l` | System.Math and System.Double operations conform to their documented .NET / IEEE 754 contracts |
| `dotnet` | `Std.ParseHost` | `parse_host.l` | System.Double/Boolean.TryParse conform to their documented .NET contracts |
| `dotnet` | `Std.PathHost` | `path_host.l` | System.IO.Path operations conform to their documented .NET contracts |
| `dotnet` | `Std.PluginHost` | `plugin_host.l` | System.Runtime.InteropServices.RuntimeInformation and System.OperatingSystem conform to their documented .NET contracts |
| `dotnet` | `Std.PluginTrustedHost` | `plugin_trusted_host.l` | System.Runtime.Loader.AssemblyLoadContext, System.Reflection and System.Threading.Monitor conform to their documented .NET contracts |
| `dotnet` | `Std.PluginWasmBind` | `plugin_wasm_bind.l` | lyric_wasmhost (lyric-rt/src/lyric_wasmhost.c) conforms to its contract in lyric_wasmhost.h: ids are positive, strings it returns come from lyric_wasmhost_alloc, and it returns the userdata it was given from lyric_wasmhost_close |
| `dotnet` | `Std.PluginWasmLoad` | `plugin_wasm_load.l` | System.Runtime.InteropServices.NativeLibrary.Load conforms to its documented .NET contract |
| `dotnet` | `Std.ProcessCaptureHost` | `process_capture_host.l` | System.Diagnostics.Process piped stdout/stderr capture |
| `dotnet` | `Std.ProcessHost` | `process_host.l` | System.Diagnostics.Process conforms to its documented .NET contracts |
| `dotnet` | `Std.ProcessPipedHost` | `process_piped_host.l` | System.Diagnostics.Process piped stdin/stdout, System.IO.Stream/MemoryStream, System.Text.Encoding.UTF8 and System.Threading.Tasks.TaskFactory.StartNew/Task.Wait conform to their documented .NET contracts |
| `dotnet` | `Std.RandomHost` | `random_host.l` | System.Random conforms to its documented .NET contracts; the Shared property returns a thread-safe shared instance (documented since .NET 6) |
| `dotnet` | `Std.RegexHost` | `regex_host.l` | System.Text.RegularExpressions.Regex / .Match conform to their documented .NET contracts |
| `dotnet` | `Std.SecureRandomHost` | `secure_random_host.l` | System.Security.Cryptography.RandomNumberGenerator conforms to its documented .NET contracts and produces cryptographically strong output |
| `dotnet` | `Std.StringHost` | `string_host.l` | System.Text.StringBuilder, String.IndexOf(string, int, StringComparison), String.CompareOrdinal(string, string) and String.get_Chars(int) conform to their documented .NET contracts |
| `dotnet` | `Std.Task` | `task.l` | System.Threading.Tasks.Task is safe to use from several threads at once, as its .NET documentation states |
| `dotnet` | `Std.Task` | `task.l` | System.Threading.CancellationToken is safe to use from several threads at once, as its .NET documentation states |
| `dotnet` | `Std.Task` | `task.l` | System.Threading.CancellationTokenSource is safe to use from several threads at once, as its .NET documentation states |
| `dotnet` | `Std.Task` | `task.l` | System.Threading.Tasks.TaskCompletionSource is safe to use from several threads at once, as its .NET documentation states |
| `dotnet` | `Std.Task` | `task.l` | System.Threading.CancellationTokenRegistration is a plain value the BCL hands back from Register |
| `dotnet` | `Std.Task` | `task.l` | System.Threading.Tasks.Task.Wait(int) — block the caller up to timeoutMs; returns false on timeout |
| `dotnet` | `Std.TcpHost` | `tcp_host.l` | System.Net.Sockets and System.Net.Security operations conform to their documented .NET contracts |
| `dotnet` | `Std.TimeHost` | `time_host.l` | System.DateTime / System.TimeSpan / System.DateTimeOffset / System.Threading.Thread conform to their documented .NET contracts |
| `dotnet` | `Std.TlsHost` | `tls_host.l` | System.Security.Cryptography.X509Certificates operations conform to their documented .NET contracts |
| `dotnet` | `Std.UnicodeHost` | `unicode_host.l` | System.Char.GetUnicodeCategory returns System.Globalization.UnicodeCategory whose underlying type is int32 |
| `dotnet` | `Std.UuidHost` | `uuid_host.l` | System.Guid conforms to its documented .NET contract |
| `jvm` | `Std.AnnotationMetaHost` | `annotation_meta_host.l` | java.util.zip.ZipInputStream and java.lang.System.getProperty conform to their documented JVM contracts |
| `jvm` | `Std.BenchHost` | `bench_host.l` | com.sun.management.ThreadMXBean.getCurrentThreadAllocatedBytes conforms to its documented JDK contract |
| `jvm` | `Std.CharHost` | `char_host.l` | java.lang.Character character operations conform to their documented JVM contracts |
| `jvm` | `Std.CollectionsHost` | `collections_host.l` | java.util.ArrayList / HashMap conform to their documented JVM contracts |
| `jvm` | `Std.ConfigOverrideHost` | `config_override_host.l` | java.lang.System.setProperty and getProperty conform to their documented JVM contracts |
| `jvm` | `Std.ConsoleHost` | `console_host.l` | java.lang.System.{out,err,in}, java.io.BufferedReader and java.lang.Thread conform to their documented JVM contracts |
| `jvm` | `Std.EncodingHost` | `encoding_host.l` | JVM List[Byte].toArray() produces a properly typed byte array and java.lang.String.getBytes(\"UTF-8\") conforms to its documented JVM contract; pure-Lyric accumulators are safe on JVM |
| `jvm` | `Std.EnvironmentHost` | `environment_host.l` | java.lang.System and java.util.concurrent.ConcurrentHashMap operations conform to their documented JVM contracts |
| `jvm` | `Std.FileHost` | `file_host.l` | java.io.File / FileInputStream / FileOutputStream conform to their documented JVM contracts |
| `jvm` | `Std.FormatHost` | `format_host.l` | java.math.BigDecimal, java.lang.Integer, and java.util.Locale conform to their documented JVM contracts |
| `jvm` | `Std.HashHost` | `hash_host.l` | java.security.MessageDigest.getInstance(\"SHA-1\") and getInstance(\"SHA-256\") and getInstance(\"SHA-512\") conform to documented JDK SHA-1/SHA-256/SHA-512 semantics and are pure functions of their input bytes; update() over java.io.FileInputStream.readNBytes chunks digests the file's current contents |
| `jvm` | `Std.HttpHost` | `http_host.l` | java.net.http.HttpClient and javax.net.ssl / java.security TLS configuration operations conform to their documented JVM contracts |
| `jvm` | `Std.HttpServerHost` | `http_server_host.l` | java.lang.Thread.startVirtualThread, java.util.concurrent.locks.ReentrantLock and java.util.concurrent.Semaphore operations conform to their documented JVM contracts |
| `jvm` | `Std.MathHost` | `math_host.l` | java.lang.Math and java.lang.Double operations conform to their documented JVM / IEEE 754 contracts |
| `jvm` | `Std.ParseHost` | `parse_host.l` | java.lang.Double.parseDouble conforms to its documented JVM contract |
| `jvm` | `Std.PathHost` | `path_host.l` | java.io.File.separatorChar conforms to its documented JVM contract |
| `jvm` | `Std.PluginHost` | `plugin_host.l` | java.lang.System.getProperty conforms to its documented JVM contract |
| `jvm` | `Std.PluginTrustedHost` | `plugin_trusted_host.l` | java.net.URLClassLoader, java.util.jar.JarFile, java.lang.reflect.Method and java.util.concurrent.locks.ReentrantLock conform to their documented JVM contracts |
| `jvm` | `Std.PluginWasmLoad` | `plugin_wasm_load.l` | java.lang.System.load conforms to its documented JVM contract |
| `jvm` | `Std.ProcessCaptureHost` | `process_capture_host.l` | java.lang.ProcessBuilder + java.lang.Process + java.io stream contracts conform to documented JVM process/IO semantics |
| `jvm` | `Std.ProcessHost` | `process_host.l` | java.lang.Process and java.lang.ProcessBuilder conform to their documented JVM contracts |
| `jvm` | `Std.ProcessPipedHost` | `process_piped_host.l` | java.lang.ProcessBuilder + java.lang.Process piped stdin/stdout conform to their documented JVM contracts |
| `jvm` | `Std.RandomHost` | `random_host.l` | java.util.Random conforms to its documented JDK contracts |
| `jvm` | `Std.RegexHost` | `regex_host.l` | java.util.regex.Pattern and java.util.regex.Matcher conform to their documented JVM contracts |
| `jvm` | `Std.SecureRandomHost` | `secure_random_host.l` | java.security.SecureRandom conforms to its documented JDK contracts and produces cryptographically strong output |
| `jvm` | `Std.StringHost` | `string_host.l` | java.lang.StringBuilder, String.indexOf(String, int) and String.compareTo(String) conform to their documented JVM contracts |
| `jvm` | `Std.Task` | `task.l` | java.util.concurrent.atomic.AtomicBoolean is safe to use from several threads at once, as its JDK documentation states |
| `jvm` | `Std.TcpHost` | `tcp_host.l` | java.net.Socket, ServerSocket and javax.net.ssl.SSLSocket operations conform to their documented JVM contracts |
| `jvm` | `Std.TimeHost` | `time_host.l` | java.time.* / java.lang.Math.round / java.lang.System.nanoTime / java.lang.Thread.sleep conform to their documented JVM / ISO 8601 contracts |
| `jvm` | `Std.TlsClientContext` | `tls_client_context.l` | java.security.KeyStore, javax.net.ssl.KeyManagerFactory, TrustManagerFactory and SSLContext, and java.lang.reflect operations conform to their documented JVM contracts |
| `jvm` | `Std.TlsHost` | `tls_host.l` | java.security.cert / java.security.KeyFactory / java.security.Signature operations conform to their documented JVM contracts |
| `jvm` | `Std.TlsServerContext` | `tls_server_context.l` | java.security.KeyStore, javax.net.ssl.KeyManagerFactory, TrustManagerFactory and SSLContext, and java.lang.reflect operations conform to their documented JVM contracts |
| `jvm` | `Std.UnicodeHost` | `unicode_host.l` | java.lang.Character.getType conforms to its documented JVM contract; jvmCategoryToNetConvention correctly cross-references it to the .NET UnicodeCategory convention via Unicode General_Category |
| `jvm` | `Std.UuidHost` | `uuid_host.l` | java.util.UUID conforms to its documented JVM contract |

<!-- END AXIOM BASELINE -->
