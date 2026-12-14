# Await-hoist: an awaiting first element of a list literal is bound ahead of the literal (docs/70 phase 4c part 22, D1414)

`[await f(), 1]` and `for o in [Some(await f()), None]` in an async function lower from the typed IR on MSIL: the await-hoist pass no longer leaves the first element of a list or slice literal in place, because the lowerings create the list first. The other async shapes of #10044 (awaits in `if`/`match` arms that are operands, `return` with operands pending, `for` over async generators or host collections) are open.
