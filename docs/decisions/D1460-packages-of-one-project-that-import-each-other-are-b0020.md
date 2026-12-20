# D1460: packages of one project that import each other are `B0020`

**Status:** accepted; implemented.

## Context

docs/20 specifies `B0020 - circular intra-project package dependency` for `output = "single"` projects, but no code emitted it: a two-package cycle built on dotnet and the JVM, and the project front ends only fell back to the manifest's order for the members of a cycle (D1459, #10104). The one cycle in the repository's manifests, `Web` and `Web.Kernel.Runtime` of lyric-web, is gone (the interfaces they shared are in `Web.Jobs`), and the owner ruled that a cycle is an error.

## Decision

- `Lyric.Pipeline.pipeProjectPackageCycles` finds the groups of project packages that reach each other through the imports among the project's own packages (a package importing its own package, as a `@test_module` merged into it does, is not a cycle: `test-package-merge-e2e.sh` caught the first version, which counted it); `pipeReportPackageCycles` prints `error[B0020]: circular intra-project package dependency: A, B import each other; ...` once per group, naming every package, and the project front ends of dotnet, the JVM and native stop before checking any package.
- `jvm_manifest_package_cycle_self_test.l` (#6024, a regression test that such a project builds) is inverted, not deleted: the same fixture must fail on dotnet and the JVM and write no output. `testdata/reject/package_cycle` is in the reject corpus (dotnet and the JVM) and `scripts/ci/package-cycle-e2e.sh` checks all three targets for the code, both package names, no output and no panic or stack text.
- docs/01 and the book's B-series table document the code; docs/20's text is unchanged.
- `pipeDependencyOrder` keeps its fallback for the members of a cycle; it is unreachable from a build now.
