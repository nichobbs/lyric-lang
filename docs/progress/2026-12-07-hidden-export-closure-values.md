# 2026-12-07: hidden exports follow functions used as values (D1225)

docs/70 phase 5b, part 3, slice 1.

- `calleeKeysOfBody` collects `XGlobal` as well as direct callees, so a private helper used as a value is a hidden export.
- The closure's depth cap (`hiddenExportRounds`, 64) is reported as T0223 rather than truncating silently.
- Four new cases in `iface_build_self_test.l`; the census stays at 115 of 115.
