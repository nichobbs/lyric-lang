# 2026-12-07: a bound call of a Self-typed interface method builds (D1230)

A generic function calling an interface method through a `where T: Iface` bound, where the method takes or returns `Self`, failed `lyric build` with I0003 (no symbol entry for the interface method). The builder now converts `Self` in the method's signature as the interface's `Self` (D1230); regression cases in `tir_build_self_test.l` and `tir-builder-shapes-e2e.sh`.
