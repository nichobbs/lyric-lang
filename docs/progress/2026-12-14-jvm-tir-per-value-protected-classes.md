# JVM: the members of per-value protected classes lower from the typed IR (docs/70 phase 4b part 22, D1420)

`Ring__V3` and `Slots__V2` members are the type's one generic member lowered per class with the value parameter bound to the class's value. Verified by `protectedvalue.l` and `valueprotected.l` (9 of 9 and 7 of 7 from TIR).
