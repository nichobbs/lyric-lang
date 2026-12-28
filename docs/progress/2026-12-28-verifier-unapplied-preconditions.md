# The verifier no longer drops a precondition goal (#10383, D1601)

A `@proof_required` call of an imported function the verifier did not admit, or
of any function in another file of the package, had no precondition goal, so a
proof reported every obligation discharged while the call violated a
`requires:`. Such a call is now `V0033`, and sibling-file functions are applied
by their contracts (`verifier_iface_self_test.l`).
