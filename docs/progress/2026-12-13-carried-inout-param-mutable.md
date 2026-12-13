# 2026-12-13: a carried inout/out parameter's local is assignable (#10004)

`Tir.Build.readCarriedBody` built every parameter local of a carried generic with `mutable = false`, so a carried body that assigns an
`inout` or `out` parameter (`IrLib::putBox[Int]`, `IrLib::countUp[String]` in `scripts/ci/inout-receiver-e2e.sh`) failed the verifier's
`assign-mutable` rule in its instances. The parameter local is now mutable exactly when its mode is not `in`, as for a parameter of the
checked package (`declareLocal(env, p.name, t, p.mode != PMIn)`). `isKnownVerifierGap` (D1388) no longer exempts `assign-mutable`; the
unit test pins that it fires on a carried instance. `inout-receiver-e2e.sh` passes on dotnet and the JVM with the exemption gone.

The other half of #10004 is not a builder inconsistency. An imported opaque type has no fields in the consumer's entries
(`ownOpaqueFields`: its representation is readable only in the declaring package), so the carried body of
`VgLib::Win.sum[2]` (a member of a value-generic opaque type, `value-generic-record-e2e.sh`) reads `cells` from an entry with none and
fails `field-exists`. Fixing it means carrying the opaque type's field layout in the package interface for the carried bodies that read
it, which is a design change of the interface; the narrow exemption (instances at a length, rule `field-exists`) stays, with the cause
recorded on #10004.
