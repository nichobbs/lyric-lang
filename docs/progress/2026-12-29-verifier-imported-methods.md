# Verifier: methods of imported records

- #10383: a method of a record from a package read from source is applied by its contract (D1633). A
  record with a method the proof cannot apply stays unmodelled.
- #10383: a callee of another file or package over a record with a `var` field is no longer applied, since
  the proof does not track a write to it (D1653). The same-file case is #10461.
