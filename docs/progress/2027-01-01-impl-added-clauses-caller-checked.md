# The clauses an `impl` adds are checked at the caller (#10393, D1699)

A direct cross-package call of an `impl` method now checks the `requires:` clauses the `impl` adds, after the
interface's, and names the `impl` method with the clause's line and the calling line. The clauses are held in a
hidden entry per method (`__lyric_mpre_<Iface>_<Type>_<method>`), in which bare field names and sibling calls are
written through the receiver.

Also fixes the direct-call check added in #10672 for an interface declared in a different package than the
`impl`: the method name was read from the DefPath key as `$impl`, so no entry was found and the call was checked
only in the callee. #10672's own test had its interface in the `impl`'s package, where the call is lowered
through the interface and was already caller-checked. `scripts/ci/release-contracts-e2e.sh` now covers an
interface in a third package.

Still callee-checked: generic interfaces and `impl`s, `impl`s from built libraries, and an `impl` for a record
declared in another file.
