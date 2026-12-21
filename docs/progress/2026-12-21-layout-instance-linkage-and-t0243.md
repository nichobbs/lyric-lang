# 2026-12-21: layout instances are recorded in the package interface, and a consumer that needs an unrecorded one gets T0243

D1553 (docs/70 phase 5b, #10207 PR 5): the MSIL and JVM backends write an instance row and member rows for each layout instance a package holds, and the layout-sensitive bit on its sensitive types; a restored layout-sensitive type is sensitive in its consumer; a consumer instance a restored package did not record is T0243. `layout-linkage-e2e.sh`. Binding a consumer to the recorded instance instead of its own copy, and a JVM restored-JAR fixture, remain.
