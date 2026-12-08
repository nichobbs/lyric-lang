# Owner rulings for Q-TIR-002 and Q-TIR-006 (D1216, D1186)

docs/70 phase 6b, part 2, slice 0 (docs only). Q-TIR-002 is confirmed conservative (D1216): a `@proof_required` caller assumes an imported postcondition only from a `Proven` or `@axiom` callee, as D1181 implements. Q-TIR-006 is resolved (D1186): the interface carries a wire or config template and a `scope` declaration as the template's TIR with its parameters, expanded by `Lyric.WireExpand` in the consumer once it consumes TIR (not implemented here). docs/70 §15 and docs/06 are updated.
