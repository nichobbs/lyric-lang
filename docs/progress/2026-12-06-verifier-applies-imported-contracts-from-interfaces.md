# 2026-12-06: the verifier applies imported contracts read from package interfaces (docs/70 phase 6b, D1181)

Shipped: `Lyric.Verifier.importScopeWithInterface` and the `Lyric.VerifierIface` package. A proof of a file that imports a package known by its interface applies each public function's recorded contract: the precondition is a goal at the call, the postcondition is assumed after it. A `@proof_required` caller assumes an imported callee's postcondition only when the callee is proven or an axiom (`postconditionAssumed`, the conservative default of Q-TIR-002); an incomplete contract or an overloaded name applies nothing.

Tested by `verifier_iface_self_test.l` (7 cases); `verifier_self_test.l` and `modechecker_self_test.l` unchanged.

Not yet: `lyric prove` reading the interfaces of restored dependencies and recording `Proven`; V0001/V0002 decided per function (slice 3).
