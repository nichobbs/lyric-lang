# D1016: native builds the vtables of generic record and union instances where the instance is registered

Status: accepted (docs/70 phase 4a, #8613; follows D1015).

## Context

An upcast of an instance of a generic record or union to an interface it implements through `impl[T] I for R[T]` (`Pair[Int]` to `Shows`, #8300) lowered on the AST path, which builds the instance's vtable on the first upcast (`genericImplVtable`). The TIR lowering reads the vtable from `TirLowerEnv.ifaceVts`, filled when the unit's maps are built, so it found none for the instance and refused ("an upcast of #N to #N (vtables of the record: [], of the interface: [])"). Generic-record impls reach the plugin generator's output (lyric-ui widgets) and `generic_impl_self_test.l`.

## Decision

1. `registerTirInstances` records each registered record or union instance's IR name (`instIr`) and its `instMeta` (generic key and argument types), the facts `genericImplVtable` reads.
2. `tirUnitMaps` then builds, for every instance and every interface of the unit, the vtable `genericImplVtable` builds (or finds the one already registered) and enters it in `ifaceVts` under the instance's id. An instance with no such impl is skipped.
3. A by-value instance that an interface boxes (#8010) is laid out with its box type, as a non-generic one is, once its vtable exists.

## Consequences

`generic_impl_self_test.l` lowers 5 of 5 functions from TIR on native (it was 3 of 5) and `ui-widget-plugins-e2e.sh native native` reports no AST-path function. Instance vtables of impls nothing upcasts are now emitted too, as constant data and the impl methods' specialisations.
