# D1405 - `lyric test` decides whether a library package declares `main` with `Release.declaresEntryMain`, so a doc-comment example does not put the entry's package before the library

**Status:** shipped

## Decision

D1400 made `lyric test`'s fallback build (library plus entry, used when the shared-library link is refused) list the library packages before the entry's package, so the interfaces a library carries, defaults included, are registered before the entry is built. It kept the entry first when a library package declares a `main` of its own, because entry-point selection is positional (#2885). The check for that was `Str.contains(src, "func main(")` over each library file.

That substring also matches documentation. `lyric-ui/src/host_web.l` and `host_desktop.l` open with a `//!` block showing `func main(): Unit {` as a usage example, so the test of `lyric-ui` took the entry-first order, built `Ui.HostTests` before `Ui.Host`, found no interface for it and reported I0002 "a default argument declared in another package" at every `Host.SessionRegistry()` (#10032). The interface did carry `SessionRegistry`'s field defaults (`newMap()` for `byId` and `byConnection`; `lyric interface dump` shows them) and the TIR builder reads them correctly when the interface is registered, for protected types and records alike. The shared-library link that normally avoids the fallback was refused for `host_tests.l`, which is why only some tests of a package met it.

The fallback now asks `Release.declaresEntryMain`, the scan `lyric build` already uses to pick an entry package: it skips `//` comments, triple-quoted strings and requires `func main()` at the start of a line. A library with a real `main` still keeps the entry first (#10025, #10026 remain the open limits of that shape). No interface format or builder change: the builder was right to count a default whose declaring package's interface was not registered.

## Tests

`scripts/ci/test-package-order-e2e.sh` gains a project whose library package has a `//!` example naming `func main()`, a protected type and a record with `newMap()` field defaults, and a non-literal `pub val` that forces the fallback build; a separate test package constructs them leaving the fields out, under strict mode on dotnet and JVM (the native lane skips it as the main-declaring case does). The case fails on the previous compiler. `lyric test --manifest lyric-ui/lyric.toml --target dotnet` passes under `LYRIC_MSIL_TIR_STRICT=1` and without it.

## Consequences

`lyric-ui`'s tests no longer report I0002 under strict mode, which unblocks switching every MSIL package to strict (docs/70 phase 4c part 19).
