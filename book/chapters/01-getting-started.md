# Getting Started

Before you can write Lyric, you need a working compiler. This chapter gets you from zero to a compiled and running program. Along the way you will meet the basic anatomy of a Lyric source file, the handful of tools you will use constantly, and what Lyric errors look like when they occur.

## Installing the compiler

The `lyric` compiler ships as a standalone binary. There are two install paths depending on whether you have the .NET SDK available.

**Option A — .NET global tool (recommended if you already have the .NET 11 SDK):**

```sh
dotnet tool install -g lyric
```

This is one command. The tool is published to NuGet.org and includes the stdlib bundle; no separate download is needed.

**Option B — standalone binary (no .NET SDK required):**

```sh
curl -fsSL https://raw.githubusercontent.com/nichobbs/lyric-lang/main/scripts/install.sh | sh
```

The script detects your platform, downloads the appropriate release archive from GitHub, verifies it against the release's `SHASUMS256.txt` checksum manifest (refusing to install on any mismatch), extracts it to `~/.lyric/bin`, and adds that directory to your shell profile.

On Windows, use `scripts/install.ps1` (Windows PowerShell 5.1 or PowerShell 7). It does the same verification, installs to `%USERPROFILE%\.lyric\bin`, and adds that directory to your user `PATH`:

```powershell
irm https://raw.githubusercontent.com/nichobbs/lyric-lang/main/scripts/install.ps1 -OutFile install.ps1
powershell -NoProfile -ExecutionPolicy Bypass -File .\install.ps1
# options: -Version 0.7.10  -Dir C:\Tools\lyric  -NoPath
```

Alternatively, download the archive directly from the project's GitHub releases page and place the `lyric` binary (or `lyric.exe` on Windows) somewhere on your `PATH`. Each release also publishes a `SHASUMS256.txt` checksum manifest covering every archive and the VS Code extension; verify a downloaded archive against it with:

```sh
# Linux (GNU coreutils)
sha256sum -c --ignore-missing SHASUMS256.txt

# macOS (Perl shasum has no --ignore-missing; filter to the one file you have)
grep " lyric-<version>-osx-arm64.tar.gz$" SHASUMS256.txt | shasum -a 256 -c -
```

Verify the installation:

```sh
lyric --version
```

The examples in this book use `lyric` as the command name throughout.

### Upgrading the compiler

Once installed, the compiler can easily upgrade itself to the latest released version (or a specific version) using the `lyric upgrade` subcommand:

```sh
lyric upgrade
```

By default, the command auto-detects how `lyric` was installed (via `.NET Global Tool` or as a standalone binary) and updates it accordingly.

To force a specific upgrade channel or target a specific version, use:

```sh
# Upgrade via NuGet global tool
lyric upgrade --nuget

# Upgrade standalone installation via the GitHub Releases script
lyric upgrade --github --version 0.4.6
```

You can also use `--dry-run` to preview the exact upgrade commands that would be run.

On Windows, `lyric upgrade --github` downloads and runs `install.ps1` instead of `install.sh`. The running `lyric.exe` cannot be overwritten, so the installer renames each file it replaces to `<name>.old` and removes those leftovers the next time it runs.


## Hello, world

Save this as `hello.l`:

```lyric
package Hello
import Std.Core

func main(): Unit {
  println("Hello, world!")
}
```

Build and run it:

```sh
lyric run hello.l
```

Output:
```
Hello, world!
```

That is the smallest valid Lyric program. A few things are worth noticing right away.

**Every file starts with a package declaration.** `package Hello` says that this file belongs to the `Hello` package. A package corresponds to a directory — all `.l` files in the same directory share the same package name. The file name (`hello.l`) is not meaningful to the compiler; only the package name is.

**`import Std.Core` brings in the standard library core.** `println` is defined in `Std.Core`. The import is explicit — Lyric does not have implicit global namespaces. The exception is a handful of built-in operations (`println`, `panic`, `assert`, `toString`) that are always available without import.

**`func main(): Unit`** is the entry point. `Unit` is Lyric's equivalent of `void` — a type with exactly one value, `()`. A `main` function that returns `Unit` can omit the final `return`.

**String interpolation** uses `${expr}`:

```lyric
package Hello
import Std.Core

func main(): Unit {
  val name = "world"
  println("Hello, ${name}!")
}
```

## Build vs run

`lyric run` compiles and immediately executes. `lyric build` compiles and produces a `.dll` and a `.runtimeconfig.json` alongside the source:

```sh
lyric build hello.l
# Produces: hello.dll  hello.runtimeconfig.json

dotnet hello.dll           # run the produced assembly
```

`lyric build` is incremental: if neither the source nor the standard library has changed since the last build, it is a no-op. Pass `--force` to rebuild unconditionally.

A single file compiled directly (not listed in any project's `[project.packages]`) can still see a `lyric.toml`'s dependencies: `lyric build` discovers the nearest manifest by walking up from **the source file's own directory** and, if it declares any `[dependencies]`/`[nuget]`/`[maven]`/`[features]`, resolves them the same way a project build would. There is nothing to configure — it is a no-op when no manifest is nearby, or one is found but has nothing to contribute.

A project can produce a directly-runnable launcher instead of a bare `.dll` by setting `kind = "exe"` in its `lyric.toml`:

```toml
[build]
kind = "exe"   # default: "lib"
```

This emits a native *apphost* launcher beside the managed DLL — `bin/<name>` (or `<name>.exe` on Windows) — so the program starts with `./<name>` rather than `dotnet <name>.dll`, and `lyric run` execs it directly. It is still framework-dependent (a .NET runtime must be installed). The `bundle` (self-contained) kind is reserved for future use. Packaging as a native binary is the *shape* axis, not a `kind`: set `[build] shape = "aot"` (or pass `--aot`) — see §"Build profile and output shape" below. It requires a system linker (`clang` or `ld64`) on `PATH` and supports Linux (`x64`/`arm64`) and macOS (Windows is tracked in #1975). `kind = "aot"` was removed and is now a hard error (`F0042`).

Inside a project, you can drop the arguments entirely. Running `lyric` with no
command builds the current project, and `lyric build` / `lyric restore` find the
project's `lyric.toml` by walking up from your working directory — so they work
from any subdirectory. All eight dev-loop commands (`build`, `run`, `fmt`,
`lint`, `prove`, `doc`, `test`, `bench`) do the same discovery, so they work
from any subdirectory without arguments. Run `lyric --help` for the grouped
command list.

If the nearest `lyric.toml` exists but is broken — a TOML syntax error, an
invalid field, or a `[package]` table missing a required field — the command
prints `warning: ignoring lyric.toml at '<path>': <error> (treating as no
manifest found)` and stops there rather than silently adopting a manifest
further up the tree; fix the file the warning names. A `lyric.toml` with no
`[package]` section at all (such as a workspace root) is not an error — the
walk simply continues past it.

### Scaffolding a project — `lyric init`

Rather than hand-writing `lyric.toml` and the source layout, `lyric init`
scaffolds a new package:

```
lyric init demo
cd demo
lyric run src/main.l      # prints: Hello from Demo!
lyric build               # builds demo/bin/Demo.dll
```

`lyric init [<dir>] [--name <Name>] [--lib] [--force]` creates the target
directory (default the current one), a `lyric.toml` with `[package]`,
`[project]`, and an empty `[dependencies]` table, a `src/main.l` hello-world
(or `src/lib.l` with `--lib`), and a `.gitignore`. The package name is derived
from the directory name (capitalised to the `UpperCamelCase` convention) unless
`--name` overrides it; a name that isn't a valid identifier is rejected with a
hint to pass `--name`. An existing `lyric.toml` is never overwritten without
`--force`.

### Build profile and output shape

Two independent axes control how a build is compiled and how it is packaged.
They are separate from `--target`, and from each other.

**Profile** — how the code is compiled:

| Flag | Meaning |
|---|---|
| `--debug` *(default)* | integer overflow panics; all contracts checked; native builds use `-O0` |
| `--release` | integer overflow wraps; `ensures:` and internal `requires:` not checked; native builds use `-O2` |

The profile does not yet change the IL or bytecode of a `--target dotnet` or
`--target jvm` build (the runtime's JIT optimises both alike), and no target
emits debug information yet; both are tracked gaps (#8946, docs/63).

**Shape** — how the artifact is packaged:

| Flag | Meaning |
|---|---|
| `--shape portable` *(default)* | framework-dependent; needs a runtime installed |
| `--shape standalone` / `--standalone` | bundles a runtime into a directory, still JIT-compiled (`-o <dir>`; host platform only) |
| `--shape aot` / `--aot` | ahead-of-time compiled to a native binary |

Any profile combines with any shape. `--release --shape portable` gives you an
optimized framework-dependent DLL — the right artifact to publish to NuGet —
and `--debug --aot` gives you a debuggable native binary.

> **Changed in this release.** `--release` used to imply a self-contained
> Native AOT binary. It now selects the optimization profile only. To get the
> old behaviour, pass `--aot` as well:
>
> | Before | Now |
> |---|---|
> | `lyric build --release app.l` | `lyric build --release --aot app.l` |
> | `[build] kind = "aot"` | `[build] shape = "aot"` |
>
> `[build] kind = "aot"` is a hard error (`F0042`) rather than a silent
> remap, so a manifest can never be quietly downgraded to a portable DLL.

### Contract checking — `[contracts]`

By default, all contracts (`requires:`, `ensures:`, `invariant:`) are synthesized as runtime assertions during compilation. You can disable this at the project level via `lyric.toml`:

```toml
[contracts]
enabled = false   # default: true
```

When `enabled = false`, the compiler parses and type-checks all contract clauses (so errors in contract expressions are caught), but omits **user-level checks** (`requires:` and `ensures:` assertions). However, **system-level checks always run**: loop invariants, protected-type invariants, and range checks for refined types are never omitted. This is useful for production builds where contract overhead is unacceptable and all contracts have been formally verified offline, while still preserving language-level invariants and bounds checks. Proof obligations for `lyric prove` are unaffected by this setting.

When `enabled = true` (the default), every `requires:` and `ensures:` clause is compiled into a runtime assertion. In `@runtime_checked` modules (§6.4 of the language reference), these checks execute in both debug and release builds. The setting applies to the entire project; if a project needs a mix of checked and unchecked code, split it across distinct `lyric.toml` projects.

### Native binaries — `lyric build --release --aot`

For deployment, `lyric build --release --aot hello.l` produces a
**self-contained Native AOT binary** — a single executable with no .NET runtime
required on the target machine:

```sh
lyric build --release --aot hello.l
# Produces: hello   (a native executable; hello.exe on Windows)
./hello
```

Under the hood the compiler invokes `ilc` (the .NET Native AOT compiler) and
`clang` directly — no generated C#, no `dotnet publish`. `clang` must be on
`PATH` (e.g. `apt install clang` on Debian/Ubuntu, `dnf install clang` on
Fedora). Any ILC trim/AOT warnings are shown. `--rid <rid>` selects a runtime
identifier (default: your host), and `-o` overrides the output path.

This is equivalent to setting `[build] shape = "aot"` in your `lyric.toml` and
running `lyric build`.


On the JVM target, `lyric build --release --aot --target jvm hello.l` does the same
job through GraalVM **`native-image`**: it builds the ordinary bundled JAR, then
compiles that JAR ahead-of-time into a standalone executable that needs no JVM
installed:

```sh
export GRAALVM_HOME=/path/to/graalvm-jdk-21
lyric build --release --aot --target jvm hello.l
./hello
```

`native-image` is looked up in `$GRAALVM_HOME/bin`, `$JAVA_HOME/bin`, then on
`PATH`, and needs a C toolchain plus zlib headers (`apt install build-essential
zlib1g-dev`). The build passes `--no-fallback`, so if GraalVM cannot produce a
truly standalone image it fails rather than emitting a launcher that still
requires a JVM. `native-image` cannot cross-compile, so `--rid` may only name
your host platform.

> **Scope today.** `--shape aot` covers Linux (`x64`/`arm64`) and macOS (`x64`/`arm64`) on both the .NET and JVM targets. Windows is tracked in [#1975] and fails
> loud rather than emitting a managed artifact.

[#1975]: https://github.com/nichobbs/lyric-lang/issues/1975

### The LLVM native target — `lyric build --target native`

Distinct from `--aot` on the .NET target (which AOT-compiles the managed build with `ilc`),
`lyric build --target native hello.l` compiles Lyric source directly to LLVM
IR and drives `clang` to produce a self-contained executable with no
managed runtime at all — no .NET, no JVM:

```sh
lyric build --target native hello.l
# Produces: hello   (a native executable)
./hello
```

`clang` must be on `PATH`; the binary links against the `lyric_rt` runtime
library (ARC intrinsics, strings, POSIX helpers), `libm`, and `libpthread`.
A release archive carries both the stdlib sources (`lib/std/`) and the runtime
(`lib/lyric_rt.a`), so an installed `lyric` builds native programs with no
environment variables set. The NuGet global tool does not: with it, point
`LYRIC_STD_PATH` at a checkout's `lyric-stdlib/std` and `LYRIC_RT_PATH` at a
`lyric_rt.a` (`make -C lyric-rt`).
`--triple <llvm-triple>` cross-compiles (default: the host triple) and
`--opt 0|1|2|3|s` sets the clang optimisation level (default `2`).
`lyric run --target native <file.l>` builds and runs in one step.

A native build type-checks the standard library packages it bundles; the results
are cached in `~/.lyric/cache/native-stdlib-check/` (`LYRIC_CACHE_DIR` relocates
it, `LYRIC_CACHE_DIR=off` disables it), so only the first build after a compiler or
stdlib change pays for the check. The directory is safe to delete.

`--triple wasm32-wasi` produces a WebAssembly module instead of a host
executable. It needs a [wasi-sdk](https://github.com/WebAssembly/wasi-sdk)
(`WASI_SDK_PATH`) and the wasm32 runtime (`make -C lyric-rt wasm32-wasi
WASI_SDK=...`), and the result runs under a WASI runtime:
`wasmtime run --dir=. hello.wasm`. Files, the clock, random numbers,
arguments and the console work; processes, sockets, threads and TLS are not
available on WASI. A program that uses them still builds. Spawning a process or dialling
a connection returns the `Err` the library reports for any failed spawn or
connect; `Std.HttpServer.startListener` panics on its failed bind.

On Windows the native target is `x86_64-pc-windows-msvc`, the default
triple of an LLVM install there. It needs LLVM (clang and `lld-link`) and the
Visual Studio C runtime and Windows SDK (the Build Tools are enough), and the
Windows runtime archive (`make -C lyric-rt windows`, or CMake on Windows:
`cmake -S lyric-rt -B build -G Ninja -DCMAKE_C_COMPILER=clang`, then point
`LYRIC_RT_WINDOWS_PATH` at the `lyric_rt.lib` it builds). From Linux, the same
`--triple x86_64-pc-windows-msvc` cross-compiles when `INCLUDE` and `LIB` name
an MSVC CRT and Windows SDK. The output is `hello.exe`. Text crosses the Win32
API as UTF-16, so file names, arguments, environment variables and console
output with non-ASCII characters work whatever the console code page. Child
processes work as on Linux; a bare program name is looked up on `PATH` (never
in the current directory), and a batch file (`.bat`, `.cmd`) is refused, since
Windows would run it through `cmd.exe`: spawn `cmd.exe` with `/c` yourself if
that is what you want. Sockets and HTTPS work too: TLS is Windows' own
Schannel, so certificates are checked against the Windows certificate store
and no OpenSSL is needed. TLS 1.3 needs Windows 11 or Server 2022.

To call a program from JavaScript add `--shape module`; to publish it as a WebAssembly
component add `--shape component`. Both, host imports, the `[wasm]` and `[npm]` manifest
tables and the NPM shim workflow are covered in Chapter 32.

Memory on this target is managed by automatic reference counting (ARC) —
there is no garbage collector. Reference cycles are not collected; break
them explicitly with `NativeWeak[T]`, whose `upgrade()` returns
`Option[T]` (`None` once the target has been released).

> **Scope today.** Linux (`x64`/`arm64`), macOS (`arm64`) and Windows (`x64`) are supported.
> The lowered surface covers scalars and strings; records (methods, field
> defaults, mutable fields), opaque types (construction, field access,
> and ARC release lower identically to a record — opacity is a
> front-end visibility rule, not a codegen difference), unions, enums,
> distinct types (range-checked), and tuples; full pattern matching;
> non-generic interfaces (`impl I for Record` dispatches through a
> per-interface vtable on an interface-typed receiver, and resolves
> directly on a concrete record receiver too) and protected types, generic
> ones included (`entry`/`func` members lock a monitor around a desugared
> inner body, and take `out`/`inout` parameters); generic records,
> unions, and functions (via call-site monomorphization); closures
> (by-value captures); and
> `NativeWeak[T]`; and `List[T]`/`Map[K, V]` with `for` loops, indexing,
> and the `Std.Collections` accessors (map keys must be String or a
> scalar type); `slice[T]` (shares the list representation, immutable by
> construction), unlocking bytes-mode file I/O, directory listing, and
> `Std.Environment.args()`. A non-generator `async func` compiles to a
> real LLVM coroutine on a cooperative single-threaded scheduler: a
> direct call awaits in place, `spawn f(...)` holds the task for a
> later `await`, spawned tasks genuinely interleave, and
> `Std.Time.sleepMillis` inside an async body suspends only the
> calling task instead of blocking the thread, and
> `Std.Process.runCapture` captures subprocesses without blocking
> other tasks (with `timeoutMs` honored); `scope { }` is a real
> lexical scope; `defer` runs
> on its normal-exit paths (fall-off, `return`, `break`, `continue`).
> Standard-library modules with native kernels work out of
> the box: `Std.Console`, `Std.File` (text I/O, existence probes,
> directory create/delete), `Std.Environment` (variables, working
> directory), `Std.Process.runCapture` / `runCaptureWithInput` (argv
> list, never a shell; stdin content and deadline kills honored),
> `Std.Time` in full (clocks, `Instant`/`Duration` arithmetic,
> `addMonths`/`addYears` with day-of-month clamping, ISO-8601
> formatting and parsing), and `Std.Uuid`
> (v4 generation, formatting, and the same four-format parse contract
> as the managed targets). Raw C interop
> (`extern func`, `NativePtr[T]`,
> `nativeAddrOf`, `nativeNullPtr`, closures as C callbacks) is confined to
> `@unsafe_ffi` functions and the standard library's kernel files — the
> compiler rejects it elsewhere (`N0100`). A call to an `extern func` is
> type-checked against its declared signature like any other call; a
> closure passed for a C callback has the callback's signature minus its
> trailing `NativePtr[Byte]` userdata parameter. Constructs not yet lowered fail
> the build with a diagnostic naming the construct rather than
> miscompiling: generic interface methods, `@projectable opaque
> type` (`N0101` — no `<Name>View` twin codegen on native yet; the opaque
> type itself lowers fine without `@projectable`),
> `Set[T]`, async generators (`yield`
> inside `async func`), and a `defer` that must run during
> a `panic`. (List literals
> and module-level `val` now lower — #5977 — so `--define` /
> `@build_const` / `Std.BuildInfo` work on native single-file builds.)

## The anatomy of a Lyric file

A slightly more complex program:

```lyric
// greet.l
package Greet
import Std.Core

pub record User {
  name: String
  age: Int
}

pub func greet(u: in User): String {
  return "Hello, ${u.name}! You are ${toString(u.age)} years old."
}

func main(): Unit {
  val alice = User(name = "Alice", age = 30)
  println(greet(alice))
  
  val bob = alice.copy(name = "Bob", age = 25)
  println(greet(bob))
}
```

Output:
```
Hello, Alice! You are 30 years old.
Hello, Bob! You are 25 years old.
```

This introduces several things at once.

### `pub` marks public declarations

By default every declaration is visible only inside its own package. `pub` makes a declaration part of the package's public contract — other packages can import and use it. Here, `User` and `greet` are public; `main` is not (and doesn't need to be — the compiler finds entry points by name).

### Records are the primary data structure

`record User` declares a named collection of named fields. There are no classes, no constructors to write, no getters and setters. You get:

- Named construction: `User(name = "Alice", age = 30)`. This is the only construction form — positional construction is not allowed.
- Non-destructive update: `alice.copy(name = "Bob")` produces a new `User` with `name` changed and everything else unchanged.
- Structural equality: two `User` values are equal if all their fields are equal (a record with a `var` field compares by identity instead, unless it derives `Equals`).

### `val` is immutable, `var` is mutable

`val alice = ...` binds `alice` immutably. You cannot reassign it. For a mutable binding, use `var`. The convention in Lyric is to use `val` everywhere you can and reach for `var` only when the algorithm genuinely needs mutation.

There is also `let`, for a lazily-evaluated binding:

```lyric
let expensive = computeSomethingCostly()  // evaluated on first use, then cached
```

`let` uses .NET's `Lazy<T>` semantics — thread-safe initialisation and single evaluation.

### Parameter modes

The `in` on `pub func greet(u: in User)` is a parameter mode. It means the parameter is read-only inside the function. `in` is the default — you can omit it on any parameter — but the language allows writing it explicitly as documentation.

The other modes are `out` (the function must assign the parameter exactly once before returning) and `inout` (read and write). You will see them in Chapter 4.

::: sidebar
**Why explicit parameter modes?** In C# and Java, pass-by-reference and pass-by-value are implicit. A `ref` parameter in C# is visible at the call site (`func(ref x)`) but nothing in the signature tells a reader whether the function reads the value, writes it, or both. Lyric's `in`/`out`/`inout` make this explicit in every signature, which is useful both for readability and for the proof system (a `requires:` clause on an `in` parameter is cleaner when you can trust the parameter won't be mutated). Omitting `in` is valid — the compiler defaults to it — but the formatter always inserts it, so in practice every parameter mode is visible in formatted code.
:::

## Targets and stability at v1.0

| Target | Stability at v1.0 |
|---|---|
| `--target dotnet` | The reference channel: Lyric SemVer covers the language and the `@stable` standard library. |
| `--target jvm` | Supported and tested, with no v1.0 SemVer guarantee; breaking changes may land in minor releases and the JVM channel is versioned independently. |
| `--target native` and wasm32 | Not part of v1.0: supported and tested, with no v1.0 SemVer guarantee, versioned independently (see `docs/01-language-reference.md` section 0.1). |

The graphics and UI libraries (`lyric-ui`, `lyric-window`, `lyric-gpu`, `lyric-text`, `lyric-draw`, `lyric-game` and their companions) are experimental at v1.0: their APIs may change in any release.

## The toolchain at a glance

Core commands you will use constantly:

| Command | What it does |
|---------|-------------|
| `lyric` | Build the current project (discovers the nearest `lyric.toml`) |
| `lyric build <file.l>` | Compile for .NET (default); produce a `.dll` + `.runtimeconfig.json`; prints elapsed time on success |
| `lyric build --target jvm <file.l>` | Compile for the JVM; produce a runnable `.jar` (no `runtimeconfig.json`) |
| `lyric build --target native <file.l>` | Compile to a self-contained POSIX executable via the LLVM backend + clang |
| `lyric build --target native --triple wasm32-wasi --shape module\|component <file.l>` | Compile to WebAssembly: a module with JS glue, or a component with a WIT interface (Chapter 32) |
| `lyric build --target native --shape plugin <file.l>` | Build a trusted plugin's shared library, which a native host loads into its own process (Linux, macOS; Chapter 33) |
| `lyric build` | Build the discovered project (no source arg needed) |
| `lyric build --prove` | Build the discovered project after proving each package as `lyric prove` does, recording `Proven` per function in the package interface (also `[build] prove = true`; needs z3 or cvc5; Chapter 18) |
| `lyric run <file.l>` | Compile and immediately execute a single file |
| `lyric run <file.l> --features a,b` | Run with features from the file's `lyric.toml` `[features]` (`--features` with no manifest is `F0049`) |
| `lyric run` | Build and run the discovered project (no source arg needed) |
| `lyric run --target jvm` | Build and run the project on the JVM target |
| `lyric run --target native <file.l>` | Build the native binary and run it directly |
| `lyric --help` | Print the grouped command list |
| `lyric test <file.l>` | Run `test` declarations in a `@test_module` file (TAP-shaped output, exit 1 on failure) |
| `lyric test` | Run tests for the discovered project; falls back to scanning packages for `@test_module` |
| `lyric test <file.l> --list` | Print test titles without compiling |
| `lyric test <file.l> --filter <substring>` | Run only tests whose title contains the substring; a file with no matching test is not compiled |
| `lyric test --suite <name>` | Project mode: run only the named `[project.tests]` entry (repeatable) |
| `lyric test --target native` | Run the tests as native executables, a single file or a project's `[project.tests]` (one executable per entry); a failing assertion ends that file's run, and the runner names the test it stopped in |
| `lyric test <file.l> --fail-fast` | Stop after the first file with failing tests; print an early summary |
| `lyric test <file.l> --coverage` | Count the statement lines of the code under test (dotnet or jvm); write `coverage.info` (lcov) and `coverage.xml` (Cobertura) beside the test output |
| `lyric test --coverage --min-coverage <percent>` | Fail when the covered share of lines is under the percentage |
| `lyric check <file.l>` | Type-check without producing a usable output artifact |
| `lyric check` | Type-check the discovered project (output to `.lyric-check/`, not `bin/`) |
| `lyric bindgen` | Generate native FFI bindings (`extern func`, `foreign record`, constants) from a C header with clang |
| `lyric plugin pack [--manifest <lyric.toml>] [--targets dotnet,jvm,native,wasm,component] [--trusted] [-o <dir>]` | Build a plugin for each target and write its artifact directory `<dir>/<id>-<version>/`; `component` builds a WIT-typed component a host runs in process, `--trusted` adds payloads a trusted host may load into its own process (Chapter 33) |
| `lyric plugin check <dir> [--api <dir\|file.l\|lyric.toml>]` | Validate a plugin artifact directory, and its `plugin.sig` when it has one; with `--api`, compare its interface hashes with the host's API package (K0104) |
| `lyric plugin keygen -o <base>` | Generate an Ed25519 publisher key: `<base>.key` (secret, owner-only) and `<base>.pub` |
| `lyric plugin sign <dir> [--key <file>]` | Write the artifact's `plugin.sig` (the key can come from `LYRIC_PLUGIN_SIGNING_KEY` instead); `pack --sign-key <file>` signs while packing |
| `lyric plugin verify <dir\|zip> --key <pub>... [--publisher <name>]` | Verify an artifact's signature as a host does at load (or against a catalogue with `--catalogue <dir\|url> --catalogue-key <pub>`) |
| `lyric plugin catalogue init\|publisher\|remove-key\|revoke-key\|add\|yank\|sign <dir> ...` | Maintain a signed plugin catalogue (Chapter 33) |
| `lyric plugin install <id>[@<version>] --catalogue <dir\|url> --catalogue-key <pub> --into <dir>` | Install a signed plugin from a catalogue |
| `lyric plugin sdk --api <dir\|file.l\|lyric.toml> --lang csharp\|java\|typescript -o <dir>` | Generate a plugin SDK in another language from a plugin API package |
| `lyric clean` | Remove `bin/`, `.lyric-run/`, `.lyric-test/`, `.lyric-bench/`, `.lyric-check/`, `.lyric-release/` |
| `lyric fmt` | Dry-run: list files that would be reformatted (exit 1 if any) |
| `lyric fmt --write` | Reformat all project source files in place |
| `lyric fmt --check` | Exit 1 if any file is not formatted (CI gate) |
| `lyric fmt --diff` | Show a unified diff of what would change without writing |
| `lyric fmt <file.l> [<file2.l> …]` | Format one or more explicit files |
| `lyric fmt --stdin` | Read from stdin, write formatted output to stdout (editor integration) |
| `lyric lint` | Report style diagnostics; prints summary `N error(s), M warning(s) in K file(s)` |
| `lyric lint --error-on-warning` | Treat warnings as errors (CI gate) |
| `lyric doc <file.l>` | Generate Markdown documentation from doc comments |
| `lyric doc` | Generate docs for all packages in the discovered project |
| `lyric interface dump <file.lyri\|assembly.dll\|library.jar>` | Print package interfaces as text, each followed by its hash (docs/70 §9.6); each function shows its verification level, proof status and `requires:`/`ensures:` clauses (format 9); a .NET library embeds one per package, a JVM library one `META-INF/lyric/<Pkg>.lyri` entry per package, a native project build a `<Pkg>.lyri` beside its output |
| `lyric interface census [--verbose] [--with <library>]... <assembly.dll\|library.jar>` | Compare, per package, the declarations in the contract metadata with those built from the package interface and count the differences (docs/70 phase 5b) |
| `lyric prove <file.l>` | Type-check, then run the SMT-backed verifier on `@proof_required` modules (an ill-typed program is not proved); an Agent Skill for it is in `skills/lyric-contracts` (Chapter 18) |
| `lyric prove` | Verify all packages in the discovered project |
| `lyric prove --target <t> --features <f> --define K=V` | Type-check the program for that build before proving it |
| `lyric prove --json <file.l>` | Machine-readable goals, diagnostics and outcome counts |
| `lyric prove --proof-dir <dir> <file.l>` | Also write each obligation's SMT-LIB query to `<dir>` |
| `lyric prove --verbose <file.l>` | Also print each obligation's outcome, SMT-LIB query and solver response |
| `lyric bench <file.l>` | Measure runtime performance of `@bench_module` functions |
| `lyric bench <file.l> --target jvm` | Benchmark on the JVM target (`java -jar`) |
| `lyric bench <file.l> --target native` | Benchmark the native executable |
| `lyric bench` | Run benchmarks for all packages in the discovered project |
| `lyric bench --target jvm` | Project mode on JVM target |
| `lyric bench <file.l> --runs <N> --warmup <N>` | Control timed and warmup iteration counts |
| `lyric bench <file.l> --filter <substring>` | Run only benchmarks whose name contains the substring |
| `lyric publish` | Pack and push the current package to the configured registry |
| `lyric publish --registry <url> --api-key <key>` | Publish to a specific feed with an API key |
| `lyric publish --sign-key <file>` | Publish a source generator as its signed plugin artifact |
| `lyric restore` | Restore all dependencies declared in `lyric.toml`; writes `lyric.lock` |
| `lyric restore --locked` | Restore strictly from `lyric.lock` (fail if lock is stale) |
| `lyric restore --update <name>` | Accept a new signing key for a restored source generator (its key id is pinned in `lyric.lock`) |
| `lyric update` | Re-resolve all deps to latest compatible versions; rewrites `lyric.lock` |
| `lyric deps` | Print the resolved dependency list from `lyric.lock` |
| `lyric remove <name>` | Remove a dependency from `[dependencies]` in `lyric.toml` and re-run restore |
| `lyric search <query>` | Search the registry for matching packages |
| `lyric repl` | Start an interactive read-eval-print loop |
| `lyric repl --verbose` | REPL with diagnostic output on each evaluation |
| `lyric --sdk-info` | Print SDK root, stdlib path, and version information |

`lyric fmt` is opinionated and has no configuration. The format is the format. Run it on save.

`lyric fmt` walks the parser's red/green concrete syntax tree, so **all comments are preserved**: `///` and `//!` doc comments, `//` line comments, and `/* … */` block comments — at item, member, statement, and nested-block boundaries.  Intentional blank lines are also preserved (collapsed to at most one blank per spot, Black-style).

`lyric lint` catches seven categories of issue without needing a full compile: PascalCase for types (L001), camelCase for functions (L002), missing doc comments on `pub` items (L003), TODO/FIXME in doc comments (L004), `pub func` with a block body but no contracts (L005), and a `pub`/`internal` item's signature naming a package-private type from the same package (L007 — a receiver, parameter, return type, `pub`/`internal` field, union case payload, interface method, or `pub val` type; unusable from another package even though it compiles at its own declaration, docs/01 §3.1), and a `sql(...)` call whose argument is not a string literal, which assembles SQL at run time (L008, #8520). L001/L002 are errors; L003–L005, L007 and L008 are warnings that become errors under `--error-on-warning`. In project mode, lint prints a summary at the end: `"K file(s) clean"` or `"N error(s), M warning(s) in K file(s)"`.

## Your first error message

Understanding what the compiler says when things go wrong saves you a lot of time. Here is a simple error: calling a function with the wrong type.

```lyric
package BadGreet
import Std.Core

record User {
  name: String
  age: Int
}

func greet(u: in User): String {
  return "Hello, ${u.name}!"
}

func main(): Unit {
  println(greet("Alice"))    // wrong: "Alice" is a String, not a User
}
```

The compiler produces:

```
badGreet.l:15:11: error E0201: type mismatch
  expected: User
     found: String
  note: argument 1 to greet()
```

Lyric errors report the file, line, and column; name the expected and found types; and identify which argument caused the mismatch. You will not see "expected identifier, found ';'" when you pass the wrong type to a function.

Here is an exhaustiveness error — one of the errors you will come to appreciate:

```lyric
package ShapeDemo
import Std.Core

union Shape {
  case Circle(radius: Double)
  case Rectangle(width: Double, height: Double)
}

func area(s: in Shape): Double {
  return match s {
    case Circle(r) -> 3.14159 * r * r
    // forgot Rectangle!
  }
}
```

```
shapeDemo.l:11:10: error E0301: non-exhaustive match
  missing case: Rectangle
  note: if you intend to ignore this case, use: case _ ->
```

The compiler names the missing case. If you add a new variant to a union later, every `match` in the codebase that covers that union will fail to compile until you handle the new case. This is one of the practical payoffs of sum types — a change in the data model propagates as a compile error, not a runtime crash.

## Reading doc comments

Lyric supports three kinds of comments:

```lyric
// Regular line comment — not included in documentation

/// Doc comment for the following item (Markdown)
/// The compiler extracts these for `lyric doc`.

//! Doc comment for the enclosing module (placed at the top of a file)
```

Use `//!` — not `///` — for a file-header doc block at the top of a file. `///` attaches to the *item that follows it*, so a `///` before the `package` declaration has nothing to document and is rejected with `error[P0020]: a '///' doc comment before 'package' has no item to document; use '//!' for a module-level doc comment`. `//!` documents the enclosing module and belongs before `package`.

Write doc comments on every `pub` declaration. The `lyric doc` command generates Markdown documentation from them, including your `requires` and `ensures` clauses.

## The library ecosystem

The standard library (`Std.*`) covers the basics: collections, strings, JSON, time, UUIDs, HTTP primitives, and testing.  For production service work, Lyric ships a suite of standalone library packages that you add to your `lyric.toml`:

| What you need | Library | Key packages |
|---|---|---|
| Structured logging | `lyric-logging` | `Std.Logging`, `Std.Logging.Aspects` |
| HTTP server | `lyric-web` | `Web`, `Web.OpenApi`, `Web.Aspects` |
| Caching (in-memory / disk) | `lyric-cache` | `Cache`, `Cache.Aspects` |
| SQL database access | `lyric-db` | `Db`, `Db.Aspects` |
| Background jobs | `lyric-jobs` | `Jobs` |
| Email (SMTP / SES / SendGrid) | `lyric-mail` | `Mail` |
| Message queues (RabbitMQ / SQS / …) | `lyric-mq` | `Mq`, `Mq.Aspects` |
| Observability (OpenTelemetry) | `lyric-otel` | `OTel`, `OTel.Otlp` |
| Full-text search (Elasticsearch / Meilisearch) | `lyric-search` | `Search` |
| Distributed sessions | `lyric-session` | `Session` |
| Object storage (local filesystem) | `lyric-storage` | `Storage`, `Storage.Aspects` |
| Input validation | `lyric-validation` | `Validation` |
| WebSockets | `lyric-ws` | `Ws`, `Ws.Aspects` |
| Feature flags | `lyric-feature-flags` | `Flags`, `Flags.Aspects` |
| Internationalisation (i18n) | `lyric-i18n` | `I18n` |
| Protocol Buffers (proto3) | `lyric-proto` | `Proto` |
| gRPC client | `lyric-grpc` | `Grpc` |
| Liveness / readiness probes | `lyric-health` | `Health` |
| Test mocks and assertion helpers | `lyric-testing` | `Testing` |

See Appendix B §B.9 for the full module reference, and each library's `README.md` for usage examples.

## Exercises

1. **Different entry points**

   Lyric's `main` function name is a convention, not a keyword. What happens if you rename it to `run`? Try it and see what error the compiler produces.

2. **Named construction and `.copy()`**

   Create a `record Point { x: Double; y: Double }`. Construct a value with `Point(x = 1.0, y = 2.0)`, then use `.copy()` to produce a second `Point` with only `x` changed to `3.0`. Verify that the original is unchanged. Now try writing `Point(1.0, 2.0)` without field names — what error does the compiler produce?

3. **Mutating with `var`**

   Write a function that takes a mutable counter (`var count: Int`) and increments it three times in a loop, printing the value after each increment. Notice that the `for i in 0 ..< 3` syntax gives you a range of integers.

4. **Exhaustiveness**

   Add a `Triangle(base: Double, height: Double)` case to the `Shape` union from the error example above. Observe every place the compiler complains. Fix them. How does this compare to adding a new case to a C# enum?

5. **Format style**

   Write a function with poor formatting — inconsistent spacing, misaligned `=` signs, or a mix of tab and space indentation. Run `lyric fmt` on it. What changed? What didn't?
