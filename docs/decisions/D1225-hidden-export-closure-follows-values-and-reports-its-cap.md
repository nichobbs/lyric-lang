# D1225: the hidden-export closure follows functions used as values and reports its depth cap (docs/70 phase 5b, part 3 slice 1)

**Status:** accepted; implemented on the interface side. Extends D1176.

## Context

D1176 takes the closure of the private functions a carried body reaches, but followed only `XCall(Direct(..))` callees, so a private helper passed or stored as a value was not a hidden export and a consumer specialising the body could not reach it. The closure also stopped silently after 64 rounds, leaving the interface without declarations a carried body needs.

## Decision

1. `calleeKeysOfBody` also collects `XGlobal` references (a function used as a value, whether called through the value or not). An interface call names an interface method, never a private function, and adds none. A key that is not a private function of the package is filtered by the closure, as before.
2. A chain of private callees deeper than `hiddenExportRounds` (64) is T0223 ("the interface cannot record ...") instead of a silent truncation.
3. Self-tests in `iface_build_self_test.l`: a helper used as a value, a hidden generic reached only through another hidden generic, the private protected type anchor, and the depth cap. The census (`scripts/ci/iface-census.sh`) stays at parity (compiler bundle 115 of 115). The interface format does not change.
