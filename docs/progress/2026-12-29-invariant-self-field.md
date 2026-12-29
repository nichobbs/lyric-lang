# `self.<field>` in a type invariant (#10442)

`invariant: self.n >= 0` on a record or opaque type was an internal error (I0001): the construction checker renamed
bare field names but not the `self` receiver. The checker and the prover now read `self.<field>` as `<field>`.
Covered by `invariant_self_test.l` on all three targets and `verifier_records_self_test.l`.
