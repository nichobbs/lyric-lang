# MSIL via-TIR: wire factory and accessor calls (D1204)

docs/70 phase 4c, part 11, slice 2. `IoWire` lowers as a call of the static the code generator emitted for the wire (`bootstrap`, an exposed accessor), through `TirLowerEnv.wireMember`. `wire_templates_self_test` goes from 16 of 29 to 29 of 29 functions from TIR. Fixture `scripts/ci/msil-via-tir/wire.l`.
