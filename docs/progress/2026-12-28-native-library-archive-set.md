# A library builds into its native archive set (docs/76 N-P3, first slice)

With the internal switch `LYRIC_NATIVE_LIBRARY_DIR`, a native build writes each of the project's own packages as
`lib<Pkg>.a`, `lib<Pkg>.lto.a`, `<Pkg>.lyri` and `<Pkg>.native.toml` (D1580), the content of a satellite's variant
directory, with no program linked. Dependencies are compiled beside them for the records' checks and removed.
`scripts/ci/native-library-set-e2e.sh` builds a set in both profiles and builds a program against it. Satellites,
publish and restore are still to come.
