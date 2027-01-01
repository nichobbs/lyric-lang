# Direct `impl` calls check the interface's `requires:` at the caller (#10393, D1699)

A direct call, from another package of the build, of an `impl` method on a value of the implementing type now
checks the interface's `requires:` clauses before the call, through the interface's precondition entry with the
receiver converted to the interface. A failure names the interface's method, the clause's line and the calling
line, as a call on an interface-typed value does. This holds on dotnet, the JVM and native.

Still checked in the callee: the clauses the `impl` adds, generic interfaces and `impl`s, and `impl`s that come
from a built library.

Also pinned: a clause carried from a library's interface that reads `self` beside a quantifier variable builds
with `LYRIC_VERIFY_IR=1` (`scripts/ci/release-contracts-e2e.sh`).
