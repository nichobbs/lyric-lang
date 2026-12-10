# D1329: the AOT CLI pins System.Text.Json by its own version property, not the SDK minor

**Status:** accepted; implemented.

## Context

`Lyric.Cli.Aot.csproj` referenced `System.Text.Json` as `$(PinnedDotnetVersion).0`, the `<major>.<minor>.0` read from `bootstrap/global.json`. System.Text.Json is a servicing package: it ships patches independently of the SDK. When GHSA-jhxf-6qff-p2jg was published against 11.0.0, NuGet audit raised NU1903 for it, `TreatWarningsAsErrors` made that an error, and every restore of the project (the `build` job and so `build-and-test`) failed. The derived `.0` could never name the patched 11.0.1.

## Decision

The version is the explicit MSBuild property `SystemTextJsonVersion` in `Lyric.Cli.Aot.csproj`, set to `11.0.1`, with a comment saying why it is separate from the SDK pin. It is raised when an advisory names a newer patch. NuGet audit stays on, `NU1903` stays an error, and `TreatWarningsAsErrors` is unchanged.

`scripts/ci/check-dotnet-version.sh` also checks that the property's major equals the major pinned in `global.json`, as it already does for the ILCompiler reference.

No other package reference in the repository was affected: the only other restored package is `Microsoft.DotNet.ILCompiler` (already an explicit version, D-progress notes in the csproj), no `lyric.toml` `[nuget]` table names System.Text.Json, and the stdlib's `System.Text.Json` mentions are `extern type` bindings to the framework assembly, not package references.
