# MSIL typed-IR lowering: host calls with narrow and unsigned integer results (docs/70 phase 4c part 24, D1431)

`SByte`, `UInt16` and `UInt32` results of host calls lower from TIR; type-variable substitution reaches tuple signatures. Fixture `scripts/ci/msil-via-tir/host_narrow_results.l`.
