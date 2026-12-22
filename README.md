# Lyric

A safety-oriented application language targeting .NET, drawing on Ada's design principles while maintaining familiar syntax and ecosystem interoperability.

**Status:** Self-hosted compiler shipping. Lyric compiles itself: the self-hosted compiler under `lyric-compiler/lyric/` lexes, parses, type-checks, mode-checks, elaborates contracts, monomorphises, weaves aspects, and emits MSIL (`--target dotnet`), JVM bytecode (`--target jvm`), and LLVM IR (`--target native`). A 40+ module standard library and ~20 ecosystem libraries (web, mq, auth, storage, sessions, jobs, etc.) ship alongside. The compiler is pre-1.0 while the cross-backend typed intermediate representation (`Lyric.Tir`, `docs/70`) and ecosystem target bindings complete.

## What Lyric is

A general-purpose application language for building services and APIs, with:

- **Strong type system** with range-constrained subtypes and distinct nominal types
- **Representational privacy** via opaque types — no reflection can crack them open
- **Design-by-contract** as a first-class language feature (`requires`, `ensures`, invariants)
- **Compile-time dependency injection** baked into the language
- **Structured concurrency** with `async`/`await` and Ada-style `protected type` for shared state
- **Tiered visibility** — opaque domain types coexist with exposed wire-level types via compiler-generated projections
- **Optional formal verification** via SMT-solver-backed proof of contracts (per-module opt-in)

Lyric targets the .NET runtime (`--target dotnet`, leveraging reified generics, value types, and Native AOT), the JVM (`--target jvm`, emitting JVM bytecode via the self-hosted JVM emitter under `lyric-compiler/jvm/`), and native machine code (`--target native`, emitting LLVM IR linked against `lyric-rt`).

### Ecosystem Package Target Matrix

| Package | `.NET` (`dotnet`) | `JVM` (`jvm`) | `Native` (`native`) | Notes |
|---|---|---|---|---|
| `lyric-stdlib` (`Std.*`) | Supported | Supported | Supported | Full cross-target standard library (`String.normalize` / `isNormalized` require `.NET` or `JVM`) |
| `lyric-web` / `lyric-ws` | Supported | Supported | Supported (`web`) | HTTP/1.1, HTTP/2 (`dotnet`), TLS/mTLS, WebSocket, OpenAPI |
| `lyric-auth` / `lyric-session` | Supported | Supported | In-memory (`session`) | HS256 JWT, API key, in-memory session (Redis: `Lyric.Session.Redis` in lyric-ecosystem) |
| `lyric-cache` / `lyric-resilience` | Supported | Supported | Pure-Lyric subset | Redis/in-memory cache, retry/circuit-breaker/rate-limiter |
| `lyric-logging` / `lyric-otel` / `lyric-health` | Supported | Supported | Pure-Lyric subset | Structured logging, OpenTelemetry spans/metrics, health checks |
| `lyric-validation` / `lyric-forms` / `lyric-i18n` | Supported | Supported | Supported | Pure-Lyric schema validation, form models, locale bundles |
| `lyric-unicode` / `lyric-search` | Supported | Supported | Supported | Pure-Lyric UAX #9 bidi / UAX #14 line breaking / UAX #29 word boundaries, BM25/inverted-index search |
| `lyric-text` | — | — | Supported | Native-only FreeType / HarfBuzz text shaping and layout |
| `lyric-proto` / `lyric-grpc` / `lyric-mcp` | Supported | Supported | Pure-Lyric (`proto`, `mcp`) | Protobuf wire codec, gRPC over HTTP/2, Model Context Protocol |
| `lyric-mail` / `lyric-jobs` / `lyric-feature-flags` / `lyric-docker` | Supported | Supported | Pure-Lyric subset | SMTP/SES mail, cron/job runner, feature flags, Docker Engine API |
| `lyric-db` | Supported (Postgres, SQLite) | Returns `NOT_SUPPORTED_ON_TARGET` | — | JDBC kernel tracked separately |
| `lyric-mq` | Supported (`inmemory`) | Returns `NOT_SUPPORTED_ON_TARGET` | — | Broker drivers (`redis://`, `amqp://`, `sqs://`) return explicit `Err` |
| `lyric-storage` | Supported (`connectLocal`) | Supported (`connectLocal`) | — | Local filesystem is the only backend (S3 and Azure Blob removed, D552) |
| `lyric-window` / `lyric-gpu` / `lyric-draw` | — | — | Supported | Native-only cross-platform windowing, WebGPU (`wgpu`), 2D GPU vector drawing |
| `lyric-ui` / `lyric-game` / `lyric-access` | Supported | Supported | Supported | Pure-Lyric UI toolkit, 2D game engine, AccessKit tree |

## Quick start

### Prerequisites

- [.NET 11 SDK](https://dotnet.microsoft.com/download/dotnet/11.0)

### Install Lyric (binary release)

To download and install the latest pre-built Lyric compiler:

```sh
curl -fsSL https://raw.githubusercontent.com/nichobbs/lyric-lang/main/scripts/install.sh | sh
```

This script:
- Detects your platform (Linux, macOS, Windows)
- Downloads the appropriate pre-built binary from [GitHub Releases](https://github.com/nichobbs/lyric-lang/releases)
- Installs to `~/.lyric/bin` and updates your PATH

Then start a new shell and run:
```sh
lyric --version
```

On Windows, use the PowerShell installer instead (Windows PowerShell 5.1 or PowerShell 7):
```powershell
irm https://raw.githubusercontent.com/nichobbs/lyric-lang/main/scripts/install.ps1 -OutFile install.ps1
powershell -NoProfile -ExecutionPolicy Bypass -File .\install.ps1
```
It verifies the download against the release's `SHASUMS256.txt`, installs to `%USERPROFILE%\.lyric\bin`, and adds that directory to your user `PATH`. Pass `-Version 0.7.10`, `-Dir C:\Tools\lyric` or `-NoPath` to change the defaults.

**Options:**
```sh
# Install a specific version
curl -fsSL https://raw.githubusercontent.com/nichobbs/lyric-lang/main/scripts/install.sh | sh -s -- --version 0.1.0

# Install to a custom directory
curl -fsSL https://raw.githubusercontent.com/nichobbs/lyric-lang/main/scripts/install.sh | sh -s -- --dir /usr/local/bin
```

### Build the compiler from source (compiler developers only)

You only need to build the compiler from source if you are **actively making changes to the compiler itself** (i.e. editing files in `lyric-compiler/`). 

If you are developing standard/ecosystem libraries or building user applications, please use the binary release installer above.

To build the compiler:

```sh
# Bootstrap the self-hosted Lyric compiler. This downloads the latest
# self-hosted binary as stage-0 and compiles every `lyric-compiler/lyric/**/*.l`
# package into a `Lyric.Lyric.*.dll` bundle under `.bootstrap/stage1/`.
make lyric
```

### Compile and run a Lyric program

User-facing commands flow through the `lyric` binary (either installed globally via the script or accessed locally under `./bin/lyric` after building from source).

```sh
# Build: writes hello.dll + hello.runtimeconfig.json alongside hello.l
lyric build hello.l

# Build + run in one step
lyric run hello.l

# Pass args to the program
lyric run hello.l -- arg1 arg2
```

*(Note: If you built the compiler from source, replace `lyric` with `./bin/lyric` in the commands above).*

`build` is incremental — re-running with the same source and stdlib files is a no-op. Pass `--force` to always rebuild.

```lyric
package Hello
import Std.Core

func main(): Unit {
  println("Hello, world!")
}
```

### Using the standard library

The stdlib lives in `lyric-stdlib/std/`.  Import individual modules with
`import Std.X`:

```lyric
package MyApp
import Std.Core
import Std.String
import Std.Parse
import Std.Errors

func main(): Unit {
  val parts = split("a,b,c", ",")
  println(join(" | ", parts))        // → a | b | c

  match tryParseInt("42") {
    case Ok(value) -> println(value) // → 42
    case Err(_)    -> println(-1)
  }
}
```

The 40+ stdlib modules under `lyric-stdlib/std/*.l` cover the
core surface (`Std.Core`, `Std.Collections`, `Std.String`,
`Std.Char`, `Std.Iter`, `Std.Set`, `Std.Sort`, `Std.Hash`,
`Std.Format`, `Std.Stream`), data interchange (`Std.Json`,
`Std.Xml`, `Std.Yaml`, `Std.Encoding`), I/O (`Std.File`,
`Std.Directory`, `Std.Path`, `Std.Console`, `Std.Process`,
`Std.Environment`), networking (`Std.Http`, `Std.Rest`),
math/random (`Std.Math`, `Std.Random`, `Std.SecureRandom`),
text matching (`Std.Regex`, `Std.RegexSafe`, `Std.Parse`),
time/identity (`Std.Time`, `Std.Uuid`), diagnostics
(`Std.Errors`, `Std.Log`), testing (`Std.Testing`,
`Std.Testing.Property`, `Std.Testing.Snapshot`,
`Std.Testing.Mocking`).  See `docs/10-stdlib-plan.md` for the
stability cut table.

Codegen builtins (no import needed): `println`, `panic`, `expect`,
`assert`, `toString(x)` (any value → String), `format1`/`format2`/
`format3`/`format4` (`String.Format`-style with `{0}` placeholders),
`default()` (zero-init for the surrounding ascribed type).

`func name(p: out T)` and `func name(p: inout T)` lower to CLR byref
parameters; arguments must be named-variable l-values, and a
definite-assignment analysis ensures every `out` param is written
on every path before return.

The compiler resolves `import Std.X` by locating the matching `.l` source in
the `lyric-stdlib/std/` directory, compiling it on demand, and linking the produced
DLL into the user's output directory.  The search order is:

1. `LYRIC_STD_PATH` environment variable (point this at the `lyric-stdlib/std/`
   directory for out-of-tree / installed use)
2. Walk up the directory tree from the compiler binary's location looking for
   a `lyric-stdlib/std/` subdirectory (works when running inside the repo with
   `dotnet run`)

### Running the test suite

To run the compiler self-tests:

```sh
# Run a specific self-hosted test, e.g. parser, typechecker, manifest, etc.
make self-test NAME=parser

# Run the standard library tests using the built lyric binary:
./bin/lyric test --manifest lyric-stdlib/lyric.toml
```

Self-tests for the self-hosted compiler packages live next to their sources (`lyric-compiler/lyric/<pkg>_self_test.l`). Standard library unit tests live in `lyric-stdlib/tests/`.

---

## Documentation map

- [00-overview.md](docs/00-overview.md) — design philosophy, target audience, what Lyric is and is not
- [01-language-reference.md](docs/01-language-reference.md) — syntax, type system, semantics
- [02-worked-examples.md](docs/02-worked-examples.md) — non-trivial programs in proposed-Lyric
- [03-decision-log.md](docs/03-decision-log.md) — every significant design decision with rationale
- [04-out-of-scope.md](docs/04-out-of-scope.md) — what we deliberately don't do, and why
- [05-implementation-plan.md](docs/05-implementation-plan.md) — phased plan from v0.1 to self-hosting
- [06-open-questions.md](docs/06-open-questions.md) — unresolved design questions
- [07-references.md](docs/07-references.md) — external standards and prior art
- [08-contract-semantics.md](docs/08-contract-semantics.md) — operational semantics for `requires` / `ensures` / `invariant`
- [09-msil-emission.md](docs/09-msil-emission.md) — how Lyric lowers to MSIL on .NET
- [13-tutorial.md](docs/13-tutorial.md) — guided introduction for newcomers (Phase 3 / D-progress-065)
- [18-jvm-emission.md](docs/18-jvm-emission.md) — JVM bytecode emission strategy (self-hosted Lyric emitter shipped in `lyric-compiler/jvm/`)
- [44-jvm-production-readiness-plan.md](docs/44-jvm-production-readiness-plan.md) — JVM production-readiness audit and remediation plan (bands J0–J7)
- [grammar.ebnf](docs/grammar.ebnf) — formal grammar (Phase 0 deliverable #4)
- [skills/lyric-contracts](skills/lyric-contracts/SKILL.md) — an Agent Skill for writing and proving Lyric contracts with `lyric prove` (copy the directory into a tool's skills folder)

## Reading order

Newcomers: 00 → 13 → 02 → 01 → 03.
Implementers: 01 → 05 → 06.
Reviewers: 03 → 04 → 06.

## Implementation progress

See [docs/10-bootstrap-progress.md](docs/10-bootstrap-progress.md) for what has shipped vs. what's deferred, and [docs/progress/](docs/progress/) for the per-change progress log.  See [docs/05-implementation-plan.md](docs/05-implementation-plan.md) for the full phased plan.

## Contributing to the design

The decision log (03) is the canonical record of *why* the language is the way it is. Any proposal to change a fundamental design decision should reference the relevant decision-log entry and explain why the original reasoning no longer holds. New decisions get appended; reversed decisions are not deleted but marked superseded with a forward reference.
