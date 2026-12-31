# Construction sites name the file in single-file builds (#10393)

A dotnet or native build of a single file printed an empty file name in an invariant violation's construction site.
The native self-test script's function count and expected message for `invariants.l` follow the construction-site
checks (D1665).
