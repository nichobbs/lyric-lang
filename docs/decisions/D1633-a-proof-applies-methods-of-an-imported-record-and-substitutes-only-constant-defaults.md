# D1633: methods of an imported record, and defaults that name something

Date: 2026-12-29
Refs: #10383, #8616 (docs/70 10.3)

Extends D1631: a record of a package read from source may declare methods. Each method with a contract
must be one the verifier applies (its clauses name only its parameters), and each signature must name only
types the proof knows; its body is dropped. A record with any other method stays unmodelled, so a call of
one is V0033. Records known only by their interface are still modelled only when they have no methods.

A default that names a `val` or calls a function is not substituted at a call from another package or file:
the caller's scope cannot evaluate what the name means there. Such a call must pass the argument, or it is
V0033.
