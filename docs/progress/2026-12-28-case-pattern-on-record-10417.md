# Case patterns on records and other enums are T0129 (#10417)

The checker accepted a union or enum case pattern (`case Ok(v)`, `case None`)
against a record or an unrelated enum, and the build then failed with I0003 in
the TIR verifier. `caseParentMatchesScrutinee` treated every declared type that
is not a union as compatible. A case pattern now matches only its declaring
union or enum (`T0129` otherwise).
