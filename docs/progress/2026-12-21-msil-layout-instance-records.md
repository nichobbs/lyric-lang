# MSIL emits a class for each record type `Tir.Mono` makes at a layout-divergent argument (docs/70 phase 4c, D1539, #10207 PR 3a)

`Box[UInt]` is its own CLR class on dotnet now: the bridge hands the instance record entries to `tirInstancesMsil`, which emits each as `<pkg>.Box[UInt]` after the `__TirInstances` methods (fields, constructor, structural `Equals`/`GetHashCode`, and a bridge method plus `InterfaceImpl` row for each `impl` of a closed non-generic interface), with its constructor and field rows registered before any body is lowered. A direct call, a call through an interface and the `ULong` maximum print what the language specifies (`layoutimpl.l`, `msil-via-tir-e2e.sh` and `native-via-tir-e2e.sh`).

Remaining for #10207: instance unions (PR 3b), the JVM (D1540), cross-package use with T0243 (PR 5), and the removal of the D1512/D1520 layout-member machinery.
