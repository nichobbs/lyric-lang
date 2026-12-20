# D1032 - An impl member builds the clauses it inherits from its interface's method on TIR

**Status:** shipped

Docs/01 section 6.1.1: an implementation is checked against its interface method's `requires:`/`ensures:` clauses and its own, matched to the implementing method's parameters by position. The AST path does it in `Lyric.ContractElaborator.inheritedClauses`; the TIR builder built only the member's own clauses, so a function lowered from TIR (native, found with a violated inherited `requires:` that panicked as a division by zero instead of `PreconditionViolated`) silently did not assert them.

- `MemberSite` carries the clauses (`inherited`), the interface method's parameter names (`inheritedNames`) and `inheritedUnsound`. `memberSites` reads them from an interface of the same file that the `impl` names; a clause already held by the member at the same span (an interface default copied into the `impl`, #7291) is not repeated, and a signature of another arity is not the method implemented (nothing is inherited), as on the AST path.
- `buildFnCore` binds the interface's parameter names to the member's locals for the clauses only (no AST rename, so node ids and the checker's types survive), builds the inherited clauses first, renumbers each copy, then removes the aliases so the body never sees them.
- A generic interface, or an interface parameter name that is another parameter of the member, leaves the member uncovered (a counted I0002 fallback): the AST path renames the clauses there. An interface of another file or package is not seen by the builder; its restored-interface form waits for phase 5 and the JVM's `inheritsContracts` fallback stays for it.
- `renumberNodeIds` (through `mapFileNodes`) did not visit the `requires:`/`ensures:` clauses of an interface method signature, so every node of one had id 0 and the checker's recorded types collided. Signature clauses are mapped like function clauses now.

Verification: `tir_build_self_test.l` (inherited clauses over renamed parameters; the colliding-name member stays uncovered), `native-via-tir-e2e.sh` (`ifacecontracts.l`: every function from TIR, same output, same panic message as the AST path).
