# An impl of another package's interface inherits its clauses from the interface contract (docs/70 phase 5b, D1170)

The interface records the contract of every method of a non-generic interface and says whether every clause was recorded (`postComplete`). The TIR builder reads it for an `impl` of an interface of another package, places the clauses on the member over the member's parameter names, and marks a member whose interface it could not read (`inheritsKnown`). The JVM TIR lowering now lowers the members of a known interface from TIR; the rest stay on the AST path as before. See D1170.
