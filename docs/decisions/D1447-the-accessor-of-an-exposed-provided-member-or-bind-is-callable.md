# D1447 — The accessor of an exposed `@provided` member or `bind` is callable from source

**Status:** accepted, implemented (#10098)

## Context

`Lyric.WireExpand` accepts `expose` of any member of a wire, and the MSIL code generator already stores an exposed name to a static field and emits an
accessor for it. But the call `W.cfg()` of an exposed `@provided` member (or `W.Port()` of an exposed `bind`) had no type: the type checker's wire-call
typing and the typed IR builder's `wireCallOf` typed the accessor of an exposed `singleton` or annotated `val` only, so the call was I0002 at the
build gate; and the JVM registered and emitted accessors for bindings only, so it would not have linked.

## Decision

The accessor of an exposed `@provided` member has the member's declared type and returns the value given to `bootstrap`; the accessor of an exposed
`bind` is named by the interface's simple name and has the interface type. The checker (`typechecker_exprs.l`) and the builder (`wireCallOf`) type
both; the JVM registers them (`registerStaticWireSig`) and `lowerWire` emits the accessor of an exposed `@provided` member beside the binding
accessors (a `bind` is a binding, so it already had one). `Tir.Verify` accepted such an `expose` since D1445. Tests: `tir_build_self_test.l`,
`jvm-via-tir/wires3.l` and `msil-via-tir/wire2.l` (`msil-via-tir-e2e.sh`, `jvm-via-tir-e2e.sh`).
