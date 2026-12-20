# JVM on TIR: Double and Float range types (docs/70 phase 4b part 17, D1327)

`TRefined` carries floating bounds (`loF`/`hiF`, interface format 12), the builder reads them from the type as written, and the JVM lowers the range checks over `Double` and `Float` (`dcmpl`/`dcmpg`, a NaN fails); the two #9920 tolerated prefixes are gone. Fixtures `doublerange.l` and `doublerangepanic.l`. Census (the three tolerated functions of `range_subtype_self_test`): before 3 fallbacks, after 0 (to be confirmed against the census of the PR's CI).
