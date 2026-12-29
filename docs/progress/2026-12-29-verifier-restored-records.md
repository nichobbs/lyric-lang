# Verifier: records of restored packages

- #10383: `lyric prove` models a restored package's plain records from its interface and applies the
  package's functions whose signatures name them (D1632). Records with methods or invariants, generic
  records and packages that re-export are not covered.
