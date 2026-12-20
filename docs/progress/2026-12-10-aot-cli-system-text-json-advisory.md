# AOT CLI: System.Text.Json 11.0.1 for GHSA-jhxf-6qff-p2jg (D1329)

Every PR's `build` job failed with `NU1903` on `System.Text.Json` 11.0.0 once the advisory was published. `Lyric.Cli.Aot.csproj` now takes the version from the named property `SystemTextJsonVersion` (11.0.1, the first patched release) instead of deriving `<major>.<minor>.0` from `global.json`, and `scripts/ci/check-dotnet-version.sh` checks the property's major against the pinned SDK. NuGet audit and `TreatWarningsAsErrors` are untouched. `dotnet restore` of the project passes with audit on.
