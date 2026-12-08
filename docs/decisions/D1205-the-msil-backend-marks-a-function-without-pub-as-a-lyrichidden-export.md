# D1205: the MSIL backend marks a function without `pub` as a `LyricHidden` export (docs/70 phase 4c, part 11, slice 3)

**Status:** accepted; implemented. The MSIL counterpart of D1222; extends D1176 and docs/70 section 9.4.

## Context

A carried generic body of another package is specialised in the consumer and may call a private helper of the declaring package (D1176, D1213). The helper must be callable from another assembly under its normal name and must not be a binding target for a host language. The MSIL backend already emitted every top-level function, `pub` or not, as `Public | Static` on the package's `Program` class (`0x0016`), so the callability needed nothing; the marker was missing.

## Decision

A top-level function that is not `pub`, is not `main`, whose name does not start with `__`, that has no annotation, is not `async` and is not a C binding is a hidden export. The package then emits a class `<package>.LyricHiddenAttribute` (public, deriving `System.Attribute`, with a no-argument constructor that chains to `Attribute::.ctor`) ahead of its functions, and each hidden export carries a custom attribute row naming that constructor. The rule is `hiddenExportDeclMsil`, one place, and mirrors D1222 (the JVM) for the same set; it is applied after the TIR-or-AST choice (`markHiddenExportMsil`), so the two lowerings mark a function identically.

The attribute class is one TypeDef and one `MethodDef`, which the method-row pre-pass counts ahead of the package's functions when `packageHasHiddenExportMsil` holds, so the predicted tokens of every later method stay exact (the entry point included). Each package defines its own attribute type: a consumer reads the marker by name and never references it.

`hiddenEmitted` of `Pipeline.pipeCarriedProvider` can be true on MSIL from this decision; adopting the provider is the next slice.

## Verification

`msil-via-tir-e2e.sh` with the fixture `hidden` (3 of 3 from TIR, the attribute class in both builds); a reflection probe of the built assembly lists the attribute on `helper` only, with `helper`, `open` and `main` all public.
