# 2026-12-28: write-only checker tables deleted (docs/70 phase 3c, D1594)

The type-checker tables that only the deleted desugarer read, and the JVM registry's `paramDefaults`, are gone. Diagnostics are unchanged. See D1594 (#8613).
