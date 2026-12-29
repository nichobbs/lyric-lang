# `lyric publish` builds native satellites for every supported triple (docs/76 N-P4)

A native library's publish now builds one satellite per triple: all five supported ones (Linux x86-64 and aarch64,
macOS x86-64 and arm64, Windows x64), or those `[native] publish_triples` lists, cross-compiled from the publishing
machine. Nothing is pushed unless all of them build. This also fixes a bug: the satellite was built for
`[native].triple` when the manifest set one, while the index named the host's triple. `wasm32-wasip1` is still to do:
a library cannot be built for it (`N0027`), and a wasm32 program cannot link one (#10476).
