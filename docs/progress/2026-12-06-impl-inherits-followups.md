# Follow-ups to the cross-package inherited clauses (docs/70 phase 5b, D1170)

`tir-impl-inherits-e2e.sh` also builds and runs the project on dotnet, with and without `LYRIC_MSIL_VIA_TIR=1`, so the MSIL parity D1170 claims is pinned; `renameIdentsInText` is public and has a self-test (one rename, a swap, a member after `.`, a string literal, whole identifiers only); the `postComplete` read site says why the field is unconditional.
