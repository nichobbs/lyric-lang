# D1033 - A contract message names an impl member by its target type and name on TIR

**Status:** shipped

`Lyric.Tir.Contracts.ownerNameOf` cut a DefPath key at its first `(`, the parameter list's. An `impl` member's key holds `$impl(Interface)` before the name, so the message read `App.Impl.$impl requires ...` where the AST path says `App.Impl.div requires ...`. The `$impl(...)` segment (balanced parentheses) is dropped before the cut, so both paths name the member alike. Pinned by `tir_contracts_self_test.l` and by the panic-message comparison in `native-via-tir-e2e.sh`.
