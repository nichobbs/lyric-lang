# D1034 - The structural toString helpers are ordinary typed functions in the TIR

**Status:** shipped

`toString` of a record, union, enum, tuple, collection or slice is rendered by functions the type checker synthesises as untyped syntax (`__lyric_str_N`, D282) and `Lyric.Pipeline` passes each stringified operand through (`showSites`). The TIR builder read the checked file as it was, so a site stayed a bare `toString` of a structured type and the helpers had no typed bodies: native and the JVM counted "toString of <structured>" and "no TIR body", and each backend would have had to write its own renderer.

- `Lyric.Pipeline.pipeTirSource` (used by the pipeline's TIR gate, which feeds the JVM and MSIL consumers, and by the native bridge's bundled packages): when the check recorded show sites, the file is passed through `lowerShowSites` as the AST path does, given the imports the helpers name (`Std.Collections`, `Std.String`) and checked again over the same `DefPathInterner`; the TIR is built from that file and its check. A second check that reports an error leaves the file as it was, so structural `toString` stays on the AST path for it (with `LYRIC_VERIFY_IR=1` the errors are printed).
- The helpers are written with the no-source span, so every node shares one position, and the type check both skips what it records at a no-source node and keys calls, paths and patterns by span. `distinctSynthSpans` gives each such node a span of its own (a line of 1, an offset from 1000000000), and the builder maps one back to no position (`sourceSpanOf`).
- The builder's "a call the checker did not resolve" message names the callee.

Verification: `structtostring.l` in `scripts/ci/native-via-tir/` and `scripts/ci/jvm-via-tir/` (every function from TIR, same output as the AST path).
