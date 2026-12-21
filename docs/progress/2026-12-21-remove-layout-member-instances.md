# 2026-12-21: the per-member layout instances of D1512 and D1520 are removed

D1555 (docs/70 phase 4c, #10207): now that records and unions at a layout-divergent argument are types of their own on both backends (D1539, D1540, D1546, D1547), the layout-member instances and the body-less erased members of D1512 and D1520 are dead weight and are deleted from `Tir.Mono` and both backends. Output of every `layout*` fixture is unchanged.
