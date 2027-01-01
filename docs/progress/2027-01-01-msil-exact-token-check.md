# MSIL token check covers every predicted row (#8894)

I0051 now compares every Method and Field token the MSIL pre-scan predicted (type members, constructors, fields,
singletons, statics, config and wire fields, functions) with the lowered tables, by owning type and name (D1716), and
is reported as a diagnostic. `msil_codegen_diag_self_test.l` pins that a wrong row is reported.
