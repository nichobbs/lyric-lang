# B0020: packages of one project that import each other are refused (D1460, #10104)

`Lyric.Pipeline.pipeReportPackageCycles` reports `error[B0020]` naming every package of an import cycle among a project's packages, before any package is checked, in the dotnet, JVM and native project front ends; docs/20 had specified the code but nothing emitted it. lyric-web's `Web` and `Web.Kernel.Runtime` cycle was broken first (`Web.Jobs`, D1461). `jvm_manifest_package_cycle_self_test.l` (#6024) now asserts the refusal on dotnet and the JVM; `testdata/reject/package_cycle` and `scripts/ci/package-cycle-e2e.sh` (dotnet, JVM, native) pin it. Documented in docs/01 and the book's B-series table.

A package that imports its own package (a `@test_module` merged into it, `test-package-merge-e2e.sh`) is not a cycle.
