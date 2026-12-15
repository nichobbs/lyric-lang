# JVM: the default methods of a generic interface lower from the typed IR (docs/70 phase 4b part 22, D1421, #10064)

Closes #10064. A bare call of an interface method inside a default is noted as a call through the interface, and the verifier counts the interface's parameters before a described default's own. Verified by `scripts/ci/jvm-via-tir/ifacedefault.l` (15 of 15 from TIR).
