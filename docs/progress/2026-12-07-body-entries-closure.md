# 2026-12-07: a carried body's entries close over the types it names (D1228)

docs/70 phase 5b, part 3, slice 4.

- `closeBodyEntries` adds the declarations of the types a body, its parameters and result and its entries name, their fields and the cases of their unions, transitively.
- Also from the reviews of #9821 and #9822: `readCarriedBody` returns None for a member whose owner the interface does not declare, and new self-tests pin the renumbered signature of a generic member and that a generic member of a non-generic `impl` carries no body.
