# `lyric build --lto` for native builds (docs/76 N-P3, §2.2)

`--lto` (or `[native] lto = true`) links a native executable with ThinLTO,
using the bitcode archives of published libraries and the standard library.
`B0078` refuses a library without bitcode or with bitcode from a newer LLVM.
`native-prebuilt-link-e2e.sh` and `native-satellite-publish-e2e.sh` cover it.
