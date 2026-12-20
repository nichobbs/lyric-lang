# 2026-12-15 - Native refuses a wire where it is declared (D1446, #10090)

`Lyric.LlvmCodegen.tirUnitMaps` refuses a package whose TIR carries a wire with an N0007 failure naming the wire and #10090 (the native lowering's
plan: a mutable module-level slot with ARC ownership, `bootstrap` built from the `TWireDecl` as D1445 does, ASan fixtures). Before, only a call of a
wire was refused and a declared, uncalled wire was skipped. `native-via-tir-e2e.sh` asserts the refusal.
