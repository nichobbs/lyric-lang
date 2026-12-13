# D1400 - A record field default is carried at the field's type, so a bare `[]` or `None` default crosses the package boundary

**Status:** shipped

## Decision

A call that leaves out a defaulted record field or parameter of a function declared in another package takes the default the declaring package's interface carries (D482, docs/70 §9.2): the consumer's TIR builder reads the typed expression from the interface and places it at the call. `lyric-generator-sdk`'s `TypeDescriptor(cases: slice[CaseDescriptor] = [], invariants: ... = [])` was not carried, so a consumer call that left them out reported I0002 "the builder has no case for a default argument declared in another package" under `LYRIC_MSIL_TIR_STRICT=1` (#10013).

The cause was in the producer, `Lyric.Tir.Build.noteFieldDefaults` (build_pkg.l). It built each field default with `buildExpr` alone, so a default with no type of its own (`[]`, `None`) had none to build at and was dropped from the interface (dumped as `= <default>`, `dflt` absent). The package's own construction path (`noteFieldDefaultExprs`) already settled such a default at the field's type and converted a default of another type to it. `noteFieldDefaults` now does the same: the field's type (`tyOfType` of the checker's field entry, under the record's own parameters for a generic record) settles the hole, a default whose built type differs is converted with `convertValue`, and one that fails to build or convert is left out as before. A generic record still carries only a default that mentions none of its parameters.

No interface format change: the field's `dflt` and `dfltEntries` were already part of the format (D460, D482); the producer now fills them for more defaults. The consumer path is unchanged: nothing re-parses source and no call is routed to an AST fallback.

## Tests

`iface_build_self_test.l` pins that a `[]` and a `None` field default are recorded with their expressions. `default_arg_cross_package_self_test.l` (dotnet restored DLL and JVM, `ci.yml`) and `default_arg_cross_package_native_self_test.l` (the native lane) build a library with such a record and a `[]` parameter default and run a consumer that leaves them out.

## Consequences

Every package whose record fields default to `[]` or `None` now carries them, so the strict-for-every-MSIL-package census (docs/70 phase 4c part 19) no longer hits this I0002 for `lyric-generator-sdk`.
