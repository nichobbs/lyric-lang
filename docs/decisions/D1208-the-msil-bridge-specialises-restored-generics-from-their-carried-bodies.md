# D1208: the MSIL bridge specialises the generics of restored packages from their carried bodies (docs/70 phase 4c, part 11, slice 6)

**Status:** accepted; implemented. Adopts D1232 (`pipeCarriedProvider`) with `hiddenEmitted` true on dotnet (D1205). The call of a hidden function from a carried body is not lowered yet (below).

## Context

D1232 gives a backend a provider of the bodies a restored package's interface carries (docs/70 section 9.4), and holds back a body that reaches a private function the declaring package does not emit under a callable name. Every dotnet function is `Public | Static` under its normal name, and D1205 marks the non-`pub` ones `[LyricHidden]`, so on dotnet nothing is held back.

## Decision

`msilBundleTir` takes the build's `DepDefaults` (the interfaces of the restored packages, `registerRestoredInterfaces`) and, when it holds any, runs the function-only monomorphisation with `pipeMonoTirFunctionsOnlyCarried` (the provider with `hiddenEmitted` true), so a generic of a restored package is specialised from its carried body into the consumer's `__TirInstances` (D1211, D1213). With no restored interface the call is the one it was. Every `MiddleEndOptions` of the dotnet bridge sets `hiddenEmitted`, so the `--verify-ir` carried census reports the held-back count that holds on dotnet (0).

The carried body of a function that reaches a hidden function of the declaring package is specialised, but the instance then falls back to the AST specialisation (`a call of a function the code generator does not know: Lib::hiddenAdd`): the code generator knows a restored package's functions from its public contract metadata, so it has no callee for the hidden one. Resolving the hidden entries of the interface (`IfHidden` declarations, D1176) into callees with a member reference to the declaring package's host class is the next step; until then output is the AST path's, which `private-helper-carry-e2e.sh` and `msil-via-tir-e2e.sh` pin.

## Verification

`private-helper-carry-e2e.sh` (both targets, positive and negative legs), `msil-via-tir-e2e.sh` (85 fixtures), and a two-package project whose `--verify-ir` census reads `2 generic(s) specialised from a carried body, 0 held back`.
