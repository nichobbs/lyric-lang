# D1632: a proof models a restored package's record from its interface

Date: 2026-12-29
Refs: #10383, #8616 (docs/70 10.3)

D1631's rule applies to a package known only by its interface: `lyric prove` models a `pub` record the
interface describes as not generic, without members, with no invariant, with fields of primitive types or
other such records, and with literal or no defaults. A record whose attributes or invariants the interface
does not carry is not modelled, and a package that re-exports another (`pub use`) models no record, since it
may offer type names the check cannot see. A callee read from an interface is registered only when every
type its signature names is one of these.
