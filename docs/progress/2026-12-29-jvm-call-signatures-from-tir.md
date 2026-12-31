# JVM call signatures are read from the typed IR (#8894, D1625)

The JVM backend's cross-package call registry takes its parameter, result and value types from the typed IR's declarations instead of AST type expressions, and the six passes that patched it after the middle end are deleted. Wire members of another package's type now build on the JVM (#10482).

Still on the AST, for the next slice: the alias and extern-name maps and `typeExprToJvm*`.

Tests: `lyric-compiler/jvm/tir_headers_jvm_self_test.l`, `scripts/ci/jvm-via-tir-project-e2e.sh`.
