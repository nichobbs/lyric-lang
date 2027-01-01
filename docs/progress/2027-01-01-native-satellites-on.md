# Native satellites are published by default

`lyric publish` of a library that supports native now builds and pushes its satellites (docs/76 §8.1); the internal
switch `LYRIC_NATIVE_SATELLITES` is gone. A publish needs `clang` with each published target's back end and
`llvm-ar`; `[native] publish_triples` narrows the set, and a library that cannot be built natively declares
`[package] targets` without `"native"`. Closes #10559.
`lyric-otel` exports OTLP/HTTP on native through `Std.Http`, checked against a local collector in CI.
