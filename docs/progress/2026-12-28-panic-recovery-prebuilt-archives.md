# Panic recovery through prebuilt library frames is tested on every platform (#10341)

`scripts/ci/native-prebuilt-panic-e2e.sh` calls a separately compiled library that panics, breaks a contract, indexes
out of bounds and panics inside a protected entry, each time inside `Std.HttpServerHost.runGuarded`. It checks that the
guard recovers, that the locks the library's frames held are free for another thread, and that the from-source,
`objects` and ThinLTO builds print the same. It runs on Linux x86-64 and arm64, macOS, and on Windows, where the
archives are linked with `lld-link` against the MSVC CRT.
