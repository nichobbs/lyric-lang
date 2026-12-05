# D1128: the JVM TIR lowering makes the checks and keeps the evaluation orders the AST lowering has

Status: accepted (docs/70 phase 4b).

Running the 221 `--target jvm` self-test files of CI with the TIR switch on and off found twelve files that passed on the AST path and failed (or hung) on the TIR path, each a silent difference the default flip would have shipped:

- `slice(start, end)` called `Arrays.copyOfRange` unchecked, so a bad range was a host `ArrayIndexOutOfBoundsException`; it now panics with `slice(start, end) requires 0 <= start <= end <= length` (#5252).
- `s[i]` was `charAt`; a surrogate half is not a `Char` (docs/01 section 2.1), so it goes through the checked `__lyricCharAt` helper (D-progress-1006).
- A host array converted to a slice only to be passed straight back to the host (`SecureRandom.nextBytes(buffer.array())`) is passed as it is, so the host fills the caller's array and not a copy (#7283).
- A range pattern or a literal pattern on a `Float` or `Double` scrutinee compares with `fcmp`/`dcmp` (a NaN is in no range) instead of `if_icmp` on floats, which failed verification.
- `xs[i] op= f()` on an `array[N, T]` or a `List` evaluates the right-hand side before it reads the element, so a write `f()` makes to the same element is not lost (#7005).
- A call of `Std.EnvironmentHost.hostGetCommandLineArgs` is a read of the `__LyricJvmRuntime.commandLineArgs` holder the entry point fills (#5377, #6587); its Lyric body only panics where the interception is missing.
- A `try`, `defer` or `scope` in an operand with other operands waiting on the stack lost them (a handler is entered with only the exception on the stack: a stack map depth mismatch). `Lyric.Tir.AwaitHoist` has a second entry point, `hoistProtectedBundle`, that binds the operands up to such an operand to locals first; the JVM bridge runs it before the erasure pass (so a hoisted operand is bound at its own type). The await mode of the pass, which MSIL runs, is unchanged.
- The exception path out of a `scope` calls `shutdownNow` on the executor instead of `close`, which waits for every spawned task: a body that throws with a task still running hung (#5569). This also hung the standard library's server tests, which end a scope by panicking.

Covered by `scripts/ci/jvm-via-tir/boundschecks.l`, `tryoperands.l` and `scopepanic.l`.
