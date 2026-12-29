# D1631: a proof models an imported record only where its name can mean nothing else

Date: 2026-12-28
Refs: #10383, #8616 (docs/70 10.3)

`lyric prove` models a record of a package read from source, and applies that package's functions whose
signatures name it, only when: the record is `pub` and not generic; its members are fields only, of
primitive types or other such records of the same package, with literal or no defaults; no other package the
proved file or its package imports declares a type of that name, and neither does the proved package or an
`import extern`; and every such import was read. A record with methods or an invariant stays unmodelled, so
a call of one of its methods cannot lose the method's `requires:`. Packages known only by their interface are
not covered yet.
