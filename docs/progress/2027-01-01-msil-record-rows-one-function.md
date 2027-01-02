# MSIL record and impl-method rows come from one function each (#8894)

The MSIL token pre-scan gives records and exposed records their Field and MethodDef rows through
`reserveRecordRowsMsil`, and the methods of `impl` blocks, for every target kind, through one list and
`reserveImplMethodRowsMsil`. The two duplicated record arms, the four parallel lists and the five copies of the
target-matching loop are gone. No behaviour change; I0051 (D1716) checks the rows.
