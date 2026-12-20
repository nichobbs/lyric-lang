# B0020 on every project path, and an unorderable package is an internal error (D1479)

`pipeCheckPackageCycles` runs inside the dotnet, JVM and native project front ends and reports into the diagnostic sink, so `lyric check` and `lyric prove` report B0020 as a build does (D1460's check ran only in the dotnet and native compile functions). A package of several files is named once. `pipeDependencyOrder` no longer falls back to manifest positions: an unplaceable package is I0001 naming the packages. New `pipeline_package_cycles_self_test.l`; `package-cycle-e2e.sh` covers `build`, `run`, `test`, `check` and `prove` and a ring through a two-file package; `testdata/reject/package_cycle_multifile`.

The `#8187` comment sits above `generic-opaque-restored-e2e.sh` again.
