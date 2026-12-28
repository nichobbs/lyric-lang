# Proofs apply an imported function's literal defaults (#10383, D1605)

A `@proof_required` call of an imported function may leave out a parameter whose
default is a literal; the precondition is checked with that value. Before, the
call was refused. Other defaults are still refused when omitted.
