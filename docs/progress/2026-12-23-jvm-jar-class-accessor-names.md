# JVM typed-IR lowering: `isOk`/`value` on a class from a Maven jar (docs/70 phase 4b part 23, D1434)

The checker recorded the reserved `Result`/`Option` accessor names (`isOk`, `value`, ...) as builtins for any untyped receiver, so those members of a host class that came from a Maven jar (`Status.isOk()`, `Status$Code.value()`) were built as builtins with no host callee and stayed on the AST path (#10051, shape 3). The builtin is now recorded only for a real `Result`/`Option` receiver; the host member is built from the host metadata like any other. Fixture `scripts/ci/jvm-via-tir/externjar.l`.

A jar path containing `..` (`/a/b/../c.jar` in `LYRIC_FFI_JARS`) makes the member lookup fail with I0002; restored jars are absolute and normalised, so this is tracked in #10080, not fixed here.
