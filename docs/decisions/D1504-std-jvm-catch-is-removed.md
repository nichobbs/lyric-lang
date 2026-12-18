# D1504: `Std.Jvm.catch` is removed

Status: accepted. Closes #10209. Supersedes the Q-J012 resolution of D-progress-249.

## Context

`Std.Jvm.catch[T](action: func(): T): Result[T, JvmException]` was a JVM codegen
intrinsic. Its declaration in `std/_kernel/jvm.l` used `func(): T`, which is not
a type, so the file never parsed (`lyric fmt` refused it, and a call failed with
T0224). The intrinsic itself left the JVM backend with the AST lowering, and no
program in the repository called it. The checked-exception mapping for externs
(`Result[T, JvmException]`, Q-J013) is separate and works.

## Decision

Remove `Std.Jvm` (`_kernel/jvm.l`) and its bytecode-pattern test
`self_test_b127.l`. Keep `Std.JvmExceptionHost` and the extern call-site
wrapping. Unchecked Java exceptions propagate as bugs, as docs/31 §5 says.
A future catch-all would be designed against the typed IR, not restored.

## Alternative for users

For a Java API that declares a checked exception, declare it `@externTarget`
with a `Result[T, JvmException]` return: the call site is wrapped in a
try-catch (Q-J013) and a thrown exception arrives as `Err`. There is no
replacement for catching an unchecked exception from an arbitrary closure; one
would be designed against the typed IR if a caller needs it.
