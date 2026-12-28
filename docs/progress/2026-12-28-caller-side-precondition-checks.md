# A cross-package precondition failure names the caller's line (docs/70 §10.2, D1600)

A direct call of a `pub` function with `requires:` from another package of the
build now checks the clauses at the caller, and the violation message ends with
`(called at Pkg/file.l:line:column)` on dotnet, the JVM and native, in debug
and release builds. Calls within the declaring package are unchanged.

Also fixes a native crash: an `assert` or `panic` whose message is built at run
time released that message on the success path.

Remaining work (built libraries, members, declaration sites) is #10393.
