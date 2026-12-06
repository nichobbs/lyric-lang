# 2026-12-06: V0001 and V0002 per function from package interfaces (docs/70 phase 6b, D1182)

Shipped: for a package known by its interface, a `@proof_required` caller is checked per callee (V0002: the callee must be `@axiom`, `@pure` or proof-required) and V0001 fires only for an import that offers nothing callable. Qualified, aliased, selector-imported and renamed-selector calls are covered. Before this the mode checker's cross-package check was never given any import in production.

Tested by `verifier_iface_self_test.l` (11 cases); `verifier_self_test.l` and `modechecker_self_test.l` unchanged.

Not yet: `lyric prove` loading the interfaces of restored dependencies and recording `Proven`; calls through a value (`x.f()`).
