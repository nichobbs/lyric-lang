# A prebuilt native library can use a dependency built from source (#10357)

A `--target native` build consuming prebuilt libraries (docs/76 N-P1, still behind `LYRIC_NATIVE_PREBUILT_DIR`) refused
with `B0068` when a package one was compiled against came from source. Now that package's declarations are compared
against what the library relies on once its interface is built (docs/76 §4.3); it is then lowered whole, so the archive's
references resolve, and prebuilt and source module initialisers run in one dependency order. A changed or removed
declaration is still `B0068`. `scripts/ci/native-prebuilt-link-e2e.sh` covers the passing and drifted cases.
