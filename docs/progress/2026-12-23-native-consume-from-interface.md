# Native consumer reads dependencies from their interfaces: docs/76 phase N-P1

A `--target native` build can take a dependency from its `.lyri` interface and
prebuilt archive instead of its source (`LYRIC_NATIVE_PREBUILT_DIR`, an internal
switch; publish and restore are N-P3). Closes #10262.

- The library sources can be deleted: types, impls, module values, private
  functions reached by carried generic bodies and generics all come from the
  interface (docs/76 section 12.2).
- Each prebuilt package has a build record, `<Pkg>.native.toml` (D1570), and the
  consumer refuses a different runtime or code generator ABI (B0067), a changed
  dependency (B0068) and an incomplete library (B0069).
- `scripts/ci/native-prebuilt-link-e2e.sh` deletes the sources and rebuilds, and
  builds against a drifted dependency; `linkage-restored-e2e.sh` and
  `private-helper-carry-e2e.sh` have native legs.
- N-P0 review items: the runtime ABI symbol is asserted against `LYRIC_RT_ABI`,
  and the symbol scan of partitioning visits only the text after each `@`.
