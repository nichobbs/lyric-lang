# Packing the `lyric` tool requires the compiled JVM standard library (docs/70 phase 5c, D1559)

`dotnet pack` of the NuGet global tool fails when `Lyric.Stdlib.Jvm.jar` is not in `StageDir`, instead of packing a tool that cannot build for the JVM. `scripts/ci/tool-pack-e2e.sh`, run by the compiler self-test batch, packs the tool as `publish.yml` does, checks the jar is beside `lyric.dll`, installs it and builds a `--target jvm` program, and checks the failure without the jar. The release archives are a separate path (#10301).
