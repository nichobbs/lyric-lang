# The compiled JVM standard library ships with the compiler (D1559)

`Lyric.Stdlib.Jvm.jar` is now built beside `Lyric.Stdlib.dll`, packed into the
NuGet global tool, and copied beside the output of a JVM build that links it,
so `--target jvm` works with no standard-library source (docs/70 phase 5c,
#8615). The release archive still needs a `publish.yml` change to carry it (#10301).
`scripts/ci/stdlib-release-layout-e2e.sh` covers the JVM case.
