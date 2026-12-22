# D1546: MSIL emits a class hierarchy for each union type `Tir.Mono` makes at a layout-divergent argument (docs/70 phase 4c, #10207, PR 3b)

**Status:** accepted. Extends D1539 (records) to unions on MSIL; the JVM union half is D1547, the consumer check T0243 is PR 5.

## Decision

1. **Unions are instanced too.** `pipeMonoTirOwnParams` calls `monoBundleFunctionsOnlyLayout` with `unions = true`: a layout-sensitive generic union at a divergent argument (`Wrap[UInt]`) is an instance with instance cases, as D1525 specifies.
2. **The bridge hands over the cases.** `TirTypeInst.cases` holds the instance's case symbols in declaration order (`Tir.Mono`'s `cases` table), so the code generator emits the cases in that order.
3. **One class hierarchy per instance union.** `typeInstItemsMsil` emits an `MUnion` after the `__TirInstances` methods: the abstract base `<home>.Wrap[UInt]` whose methods are the interface bridges of the `impl` blocks that target the instance (they precede the base's protected `.ctor`, as `lowerMUnion` emits them), and one class `<base>_<Case>` per case with the instance's field types, the structural `Equals` and `GetHashCode` every union case has, and, for a nullary case, the static `Instance` singleton and its `.cctor`. The instance's classes register with every unit's lowering before any body is lowered (`TirLowerEnv.unions`, `.cases`), with the row accounting of the AST union (the registration in `Msil.Codegen`): bridges, base `.ctor`, then per case its `Instance` or field rows, `.ctor`, `.cctor` and the two equality methods.
4. **No silent skips.** The conditions of D1539 item 4 apply unchanged (a generic-interface `impl`, an `out`/`inout` member, a signature other than the slot's, an untyped field) and are strict fallbacks.

## Known limits (tracked, not hidden)

- A direct call of a generic union's `impl` member at a closed argument that is not an instance (`Wrap[Int].label()`), and a call of a generic union's member from inside its own erased body (`l.label()` with `l: Tree[T]`), is refused with I0004 "a call of a generic function" on MSIL today, with or without this change; it is a separate gap in the lowering of calls to generic union members (the same program through an interface, or at an instance, builds). The fixture does not rely on either.
- The JVM keeps unions erased until D1547.

## Verification

`scripts/ci/msil-via-tir/layoutunion.l` (`msil-via-tir-e2e.sh`, 5 of 5 functions from TIR): a direct call and an interface call at `Wrap[UInt]`, the `ULong` maximum, the nullary case, structural `==` and `Wrap[Int]` through the interface print the specified text; `ilverify` is clean on the built assembly; the same program in `native-via-tir-e2e.sh` prints the same text.
