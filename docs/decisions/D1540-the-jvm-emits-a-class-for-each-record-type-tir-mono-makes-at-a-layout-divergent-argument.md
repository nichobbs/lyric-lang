# D1540: the JVM emits a class for each record type `Tir.Mono` makes at a layout-divergent argument (docs/70 phase 4c, #10207, PR 4)

**Status:** accepted. Implements the JVM half of D1525 for records (PR 4a and 4b land together: the member functions of an instance type cannot be exercised before its class exists). Unions (PR 3b) and cross-package use (T0243) follow. D1525 named this lowering D1538, which was renumbered on an id clash with an external PR; D1539 is the MSIL half.

## Problem

`Box[UInt]` and `Box[Int]` are one erased JVM class `Box`, so an `impl` member that renders its type parameter cannot tell a `UInt` from an `Int`: the build was refused with J0010 ("toString of param") at the erased member, and an interface call could not have printed the unsigned value anyway.

## Decision

1. **The JVM asks for the instances.** `pipeMonoTirLayout` (the one JVM monomorphisation entry) calls `monoBundleFunctionsOnlyLayout` with `ownParams = false` and `unions = false`: a layout-sensitive generic record at a divergent argument is a type of its own, a union stays one erased type.
2. **Names.** A class and a method name are derived from the Tir.Mono instance key alone, so every unit, and the package interface's linkage table (docs/70 §9.5), spell them the same without a registry. The hash is FNV-1a, 32 bits (offset basis 2166136261, prime 16777619) over the UTF-8 bytes of the whole key, as eight lower-case hexadecimal digits; never a platform `hashCode`. `Mangle` writes every character outside `[A-Za-z0-9]` as `_`.
   - Class: `<home package path>/<Mangle(key after the first "::")>$$<hash>` (`App/Box_uint_$$7d179386`); when the package the key names is not the home, `<Mangle(that package)>_` precedes the type.
   - Member of an `impl` of the instance: a static method of the home package's class, `__tirm_<Mangle(key after the first "::"), cut to 60 characters>$<hash of the member's whole key>`, with the member's lowered signature (`self`, an instance class, first).
   - The mangling is not injective (`Box[a.b]`, `Box[a_b]`), which is why the hash of the whole key is part of every name. Two different keys that still give one class or method name in a build are a census fallback, the strict build error J0010, never an overwrite.
3. **Home.** The package that declares the generic holds the class and the member methods (`TirMono.instancesByPackage`); a generic no unit of the build declares (a restored dependency's) is held by the build's last own package.
4. **Classes.** `tirTypeInstances` emits, in the home unit and before the unit's other TIR-only functions: the instance's fields in declaration order (`final` unless `var` or excluded by the field-lock audit), the structural `equals` and `hashCode` of a record of immutable fields, a static method for every member of every `impl` whose target is the instance (lowered from the typed IR), and, for an `impl` of a closed non-generic interface, the interface in `implements` and a method of each slot's name that calls the static member. A call of a member, of the unit or any other, links to `<home class>.<member name>` (`typeInstMemberCallee`); a value of the instance has the class as its type, so a field read, a construction and an interface call link to it with no new rule.
5. **The erased member stays.** `toString` of a type-parameter value in a layout-sensitive type's erased body is `String.valueOf(Object)` under the layout policy: an argument whose layout the erased class does not tell never reaches that body, because it is an instance with its own copy (D1525), so J0010 no longer stops a build that is now correct.
6. **No silent skips.** An instance whose field has no JVM type, whose `impl` is of a generic interface (deferred, T0244), whose member the typed IR did not lower, or whose member's signature is not the interface slot's is counted in the census as a fallback and the build is refused (J0010).

## Known limits (tracked, not hidden)

- A `ref record` of immutable fields compares by identity in the AST declaration, but the typed IR does not carry the marker (#10261), so an instance gets the structural `equals` of a value record.
- A consumer's use of a restored sensitive type at a divergent argument is T0243 (PR 5); until then the restored type's instance is not in the consumer's build.

## Verification

`scripts/ci/jvm-via-tir/layoutimpl.l` (5 of 5 functions from TIR) and `layoutrecords.l` (8 of 8: three instance records, a record holding an instance, structural `==`) in `jvm-via-tir-e2e.sh`: a direct call, an interface call and the `ULong` maximum print `<3000000000>`, `<3000000000>`, `<18446744073709551615>`, `Box[Int]` stays one class, and the output equals MSIL's and native's.
