# MSIL typed-IR lowering: the state-machine field prediction counts a suspending arm's intermediate values (docs/70 phase 4c part 23, D1416)

The Pass 1 field count of an async state machine now includes the intermediate values a suspending `match` arm keeps across an await (the payload of a nested constructor pattern, a tuple, a record, the subject of an `@` binding), so `Some((n, s))` and `whole @ Some(v)` arms lower from the typed IR instead of falling back; the refusal names both counts. Tracked in #10044.
