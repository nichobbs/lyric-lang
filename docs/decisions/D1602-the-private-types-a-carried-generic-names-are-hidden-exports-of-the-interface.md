# D1602: the private types a carried body, clause or default names are hidden exports of the interface (#8546, docs/70 §9.4)

Status: accepted; implemented.

## Context

§9.4 makes a private declaration a carried body reaches a hidden export. The producer did that for private functions, `val`s and protected types, but not for private records, exposed records, unions, enums, distinct types or opaque types. A `pub` generic naming one built in its library and then failed in a consumer on `--target dotnet` with `I0004` (the JVM reads the layout from the classes, so it worked there).

## Decision

1. The producer declares, hidden, each private type that a carried body, contract clause or default names (their entries close over fields and union cases, D1228). No interface format change: a hidden declaration of these kinds already encodes.
2. A consumer declares such a type without visibility and marks it `@lyric_hidden_export`; user code cannot name it. The MSIL code generator emits a TypeRef for a marked type, without registering its bare name as a candidate, so it cannot shadow a type of the consumer's.
3. T0213 (docs/70 §14) is still not implemented. A private interface or private extern type a carried body names is not covered by this decision.
