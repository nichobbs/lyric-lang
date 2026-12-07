# 2026-12-14: the JVM backend marks a function without `pub` as `ACC_SYNTHETIC` (D1222)

docs/70 phase 4b, part 11, slice 9 (hidden exports on the JVM, §9.2 and §9.4).

- `Jvm.Codegen.markHiddenExport` flags a top-level function without `pub` (not `main`, not a `__` helper, not an annotated function) `ACC_SYNTHETIC` on both lowerings; its callability was already there (`public static` under the normal name), so no consumer-side emission is needed (3c part 12's `monoBundleCarried` instances call it as an ordinary callee of the declaring package).
- Fixture `scripts/ci/jvm-via-tir/hidden.l`, checked with `javap -v` on the AST and the via-TIR build.
- Checked: two files of one package cannot declare the same private name (`T0001`), so no `DefPath`-derived name is needed on the JVM today.
