# D1553: a package records the layout instances it made, and a consumer that needs one it did not record is refused with T0243 (docs/70 phase 5b §9.5, #10207 PR 5)

**Status:** accepted. Implements owner ruling (ii) of D1525 on top of format 13 (D1544). The MSIL half is exercised end to end; the JVM half is exercised by the producer and by the source-compiled consumer (see Known limits).

## Decision

1. **Layout-sensitive bit.** `Tir.Mono` returns its layout-sensitive generic types (`MonoResult.layoutTypes`, the D1525 fixpoint). Each backend sets `IfAttrs.layoutSensitive` on the declarations of its own sensitive types in the interface it embeds (`Lyric.IfaceBuild.withLayoutSensitiveBytes`).
2. **Instance rows.** After a package is emitted, its interface's table for the target gets, beside the function rows of D1552, an `IfLkInstance` row for each layout instance the package holds (key the instance key `Pkg::Box[UInt]`, flags `ifLinkInstance + ifLinkLayoutSensitive`) and a function row for each member of the `impl` blocks that target it.
   - dotnet (`Msil.LinkageInst`): the type row's owner is the instance's CLR class, its shape the field list `name:type;...` read from the emitted record or, for a union, the union class then its case classes; a member row's owner is `<Pkg>.__TirInstances`, its name the emitted method (`__tir_<ordinal>_<mangled key>`) and its shape `(params)ret`.
   - JVM (`Jvm.LinkageInst`): owner the instance's class (D1540 naming; a union's shape lists the sealed interface and its case classes), a member row's owner the package class, its name `typeInstMemberName(key)` and its shape the descriptor read from the emitted class file.
3. **A restored sensitive type is sensitive in its consumer.** A consumer has no member bodies of a restored type to run the fixpoint over, so `Tir.Mono` takes the declaration's bit (`restoredSensitiveKeys`) as the producer's verdict. Without it a consumer's `Box[UInt]` from a restored library was one erased type and printed `-1294967296`.
4. **T0243.** After `Tir.Mono`, each layout instance whose generic a restored package declares, where that package's interface records a table for the target and no instance row for the key, is the error T0243, naming the instance. An interface with no table for the target (a package built before its producer wrote one, or format 8 to 12) is not held to it (D1544). The consumer keeps emitting its own copy of an instance the package did record; binding to the recorded class and members instead of a copy is the follow-up of D1544 item 5.
5. **Which interfaces are read.** The checker registers a restored package's own rebuilt interface (no linkage) over the one the artifact embedded as it checks, so `DepDefaults.ifaces` after the middle end is not the producer's. The bridges snapshot the embedded interfaces when `registerRestoredInterfaces` (dotnet) and `registerRestoredInterfacesJvm` read them (`Lyric.Iface.snapshotRestoredInterface`), and the check and the sensitive keys read the snapshot.

## Known limits (tracked, not hidden)

- `--target jvm` compiles a path dependency from its source into the consumer (`workspace_builder.l`, #6697), so a JVM consumer holds a restored interface only for a registry dependency; no local fixture builds one, and the JVM check has no end-to-end test. The JVM producer rows and the source-compiled consumer are tested in `layout-linkage-e2e.sh`.
- The consumer still emits its own copy of a recorded instance (item 4).

## Verification

`scripts/ci/layout-linkage-e2e.sh` (run by `private-helper-carry-e2e.sh`, so in CI): the library's dump shows two layout-sensitive declarations, an instance row for each of `Box[UInt]`, `Box[ULong]` and `Wrap[UInt]`, and member rows; on dotnet the application that reaches the instances through the library's functions prints the specified text and the one that makes `Box[Char]` is refused with T0243. `iface_self_test.l` covers `restoredInstanceGaps`, `restoredInstanceKeys` and `restoredSensitiveKeys`.
