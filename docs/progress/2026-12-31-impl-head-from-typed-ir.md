# `impl` interface heads come from the typed IR on MSIL (#9161)

MSIL no longer looks up an `impl`'s interface name itself.  An unknown or
non-interface head is now a checker diagnostic (T0010/T0014, T0273) on every
target where it was an internal compiler error (D1684).
