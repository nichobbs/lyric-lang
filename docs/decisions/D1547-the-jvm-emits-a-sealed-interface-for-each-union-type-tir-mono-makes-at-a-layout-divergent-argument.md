# D1547: the JVM emits a sealed interface for each union type `Tir.Mono` makes at a layout-divergent argument (docs/70 phase 4c, #10207, PR 3c)

**Status:** accepted. Extends D1540 (records) to unions on the JVM; the MSIL half is D1546, the consumer check T0243 is PR 5.

## Decision

1. **The JVM asks for union instances.** `pipeMonoTirLayout` calls `monoBundleFunctionsOnlyLayout` with `unions = true`: a layout-sensitive generic union at a divergent argument (`Wrap[UInt]`) is an instance with instance cases (D1525).
2. **The bridge hands over the cases.** `TirTypeInstIn.cases` holds the instance's case symbols in declaration order (`PackageBuild.cases`), and the home rule of D1540 item 3 applies unchanged.
3. **Names.** The union's base class is named exactly as a record instance (`typeInstClassName`, D1540 item 2: `<home path>/<mangled type and arguments>$$<8 hex FNV-1a of the key>`); a case class is `<base>$<Case>` (`caseClassName`), as every JVM union case. A case class name that two keys give is the strict build error, as for a type.
4. **Emission.** `tirTypeInstances` emits an `LSealedUnion` for each union instance of the unit: the sealed interface, whose default methods are the bridges of the `impl` blocks that target the instance (each calls the static member method `typeInstMemberName(key)` of the home class, as a record's bridge does, and the interface extends the implemented interface, as for an AST union, #9470), and a final case class per case with the instance's field types, the structural `equals` and `hashCode` and `$tag`. `TirLowerEnv.typeInstUnion` and `typeInstCase` make `unionBaseOf` and `caseClassOf` answer for an instance, so a construction, a pattern, a field read and an interface call link to the instance's classes with no new rule.
5. **No silent skips.** The conditions of D1540 item 6 apply unchanged (a generic-interface `impl`, a member the typed IR did not lower, a signature other than the slot's, a field the code generator has no type for) and are strict fallbacks.

## Known limits (tracked, not hidden)

- A generic-interface `impl` on an instance union is a strict fallback (T0244 covers the two-arguments case only), as for records.
- A consumer's use of a restored union at a divergent argument is T0243 (PR 5).

## Verification

`scripts/ci/jvm-via-tir/layoutunion.l` (`jvm-via-tir-e2e.sh`): a direct call and an interface call at `Wrap[UInt]`, the `ULong` maximum, the nullary case, structural `==` and `Wrap[Int]` through the interface print the specified text, equal to MSIL's and native's.
