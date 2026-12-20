# JVM: strict mode stops tolerating extern-interface `impl` members the typed IR cannot lower (docs/70 phase 4b part 23, D1437)

Step 1 of D1125. With D1433, D1434 and D1435/D1436 every shape of #10051 is lowered from the typed IR or refused with a diagnostic, so the tolerated reason of that family (`externImplReasonPrefix`) and its relabelling are deleted.
