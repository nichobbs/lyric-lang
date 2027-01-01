# `--lto` compares upstream LLVM versions on macOS

A build record's `llvm_major`, and the local clang it is compared with, are upstream LLVM majors (D1586), so a Mac no
longer refuses bitcode cross-published from Linux because Apple numbers its clang differently (#10505).
docs/76's phases N-P0 to N-P4 are implemented. One part of N-P4 is open: a wasm32 module or component cannot consume
a published library (#10640).
A `--shape` build that depends on a published native library now says so with `B0086`, naming the libraries and #10640.
