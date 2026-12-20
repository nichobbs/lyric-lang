# MSIL typed-IR lowering: the builder's record equality functions (docs/70 phase 4c part 25, D1448)

The structural `==` helpers `__lyric_eq_<Record>` the builder synthesises are emitted from the typed IR in the `__TirInstances` class of the record's package, so the instances of a generic that compares at a record lower from TIR. Fixture `scripts/ci/msil-via-tir/eq_helper.l`.
