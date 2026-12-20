# D1469: native lowers a wire through a global slot per member (#10090)

**Status:** accepted; implemented.

Fifth slice of the typed-IR wires (D1443 to D1447); replaces the refusal of D1446.

## Decision

- Each member of a `TWireDecl` is a zero-initialised, assignable global slot, `wireslot.<Pkg>.<Wire>.<member>`, defined by `Lyric.LlvmCodegen` and owned by the wire. `Lyric.LlvmTir` lowers `XGlobal` of a member to a load of its slot and `XAssign` to `PlGlobal` to the assignment a local gets: for a reference the new value is retained and the previous one released, so a second `bootstrap` replaces the first with no leak and no double free. A scalar or by-value member is a plain store.
- `bootstrap` and the accessors are built from the `TWireDecl` as TIR functions (`LlvmTir.tirWireFns`) and lowered like any function: `bootstrap` stores each `@provided` argument, then each binding in `Lyric.Tir.Walk.wireBuildOrder` order. This differs from the MSIL model (D1445), which gives each binding a local and captures it by reference in a lambda: native closures capture a variable's value (N0024), but a lambda that reads the slot sees the value when it runs, after `bootstrap`, which is what the JVM's lambda reading the wire's field does. A read inside a lambda is not a build-order dependency (D1445) on any target.
- A wire's functions are `wire.<Pkg>.<Wire>.bootstrap` and `wire.<Pkg>.<Wire>.<exposed name>`; an `IoWire` call is a call of the function of that name, its arguments borrowed and a reference result owned by the caller. Every wire of a unit is lowered whether or not anything calls it. A wire that cannot be lowered fails the build naming the wire; a `scoped[S]` binding is refused where it is declared, naming #2972, as no backend lowers one.
- An accessor called before `bootstrap` reads the slot's zero: null for a reference, zero for a scalar, as the unset static field does on dotnet and the JVM.
- The N0007 refusal of D1446 is gone. `native-via-tir-e2e.sh` builds `wires`, `wires2`, `wires3` (the fixtures the JVM and MSIL run) and `wires4` (`bootstrap` three times, an exposed scalar read before the first) on native, compares the specified output and runs each program's IR again under AddressSanitizer.

## Not done here

Wire templates in the package interface stay with phases 5c and 6a (D1443).
