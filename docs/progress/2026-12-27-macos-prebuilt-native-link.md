# Separately compiled native builds on macOS (#10340)

`LYRIC_NATIVE_PREBUILT=lto` added `-fuse-ld=lld` on every target, and a path-dependency archive was written with
`llvm-ar`, neither of which Xcode has. macOS now links ThinLTO bitcode with Apple's linker, and archives are written
with `libtool -static -D` where `llvm-ar` is missing (deterministic, as `llvm-ar rcsD` is).
`scripts/ci/native-prebuilt-link-e2e.sh` runs in the platform suite (macOS arm64 and Linux arm64), with the `objects`,
`lto` and AddressSanitizer legs compared with the from-source build.
