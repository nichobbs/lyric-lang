# JVM on TIR: unsigned range checks (docs/70 phase 4b part 14, D1265)

An inline range over `UInt` or `ULong`, as a parameter's entry check and as a checked value, lowers from TIR: the bounds and the value are compared with `Integer.compareUnsigned` and `Long.compareUnsigned` (D1265). A `UInt` bound at or above 2^31 is handled, which the AST path's own signed check is not (#9786).

Fixture: `scripts/ci/jvm-via-tir/unsignedparam.l` (3 of 3 from TIR; it had two pinned fallbacks, "a parameter of the inline range type" and "a range check on UInt"). The strict-mode refusal test moves to `unitcapture.l`.

Census (`jvm-via-tir-e2e.sh` corpus): 4 fallbacks before, 2 after (`unitcapture`, `unitgeneric`).
