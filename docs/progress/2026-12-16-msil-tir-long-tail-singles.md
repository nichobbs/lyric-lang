# 2026-12-16 - MSIL lowers `Never` operands, `spawn` of a non-call, generic record patterns, `inout Self` fields and captured `inout` parameters from the typed IR (docs/70 phase 4c part 27, D1453)

The single-construct refusals of the strict census (`toString` of `Never`, a `Never` tuple element, `await` of `spawn if ...`, a record pattern of an in-bundle generic, an `inout Self` record field, a captured `inout` parameter) lower from the typed IR, and the two `Self`-nested interface-method reason strings are one. Fixture `scripts/ci/msil-via-tir/long_tail27.l`.

Remaining on #8613: the `Ring[T, N]` value-generic family, arrays nested in lists, `Map`-of-tuple parameters, host `HashSet`/`ValueTuple`/`ValueTask` values and the `VT[T]` fixture, compound assignments of #10049, `List[Unit]` (#10092), and emptying `strictTolerated`.
