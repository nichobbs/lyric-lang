# D1458: a `LYRIC_FFI_JARS` entry that cannot be read is `J016` naming the path (#10080)

**Status:** accepted; implemented.

## Context

`LYRIC_FFI_JARS` lists the jars the JVM auto-FFI reads host classes from (restored Maven jars, or a list set by hand). An entry that does not exist, or is not a jar, supplied no class, so a call on a class it should have supplied ended in `I0002`: "the builder has no case for an extern call the host metadata cannot resolve". That reads as a compiler defect and names neither the variable nor the path (#10080).

## Decision

- `findJarPaths` checks each entry when it reads the list, once per auto-FFI context and before any lowering: a path that does not exist or is not a file, one that cannot be read, and one whose bytes are not a readable zip directory are `error[J016]: LYRIC_FFI_JARS names '<path>', which ...`, and the build stops with a non-zero exit and no jar.
- `jvm-via-tir-e2e.sh` pins both a missing path and a file that is not a jar: J016, the path in the message, no jar written, no `I0002`, panic or stack text.
- J016 is documented in docs/01 and the book's JVM codegen diagnostics table.
- The MSIL side was checked: see the issue linked from the progress entry.
