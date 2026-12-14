# Await-hoist: an awaiting first element of a tuple is bound ahead of the statement (docs/70 phase 4c part 23, D1424)

Like a list literal's (D1414), a tuple's first element is not on an empty stack, because the tuple is created before its elements; an `if` or `match` operand whose arm awaits in that position now lowers from the typed IR. Tracked in #10044.
