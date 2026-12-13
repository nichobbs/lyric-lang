# MSIL: no shape keeps the AST monomorphiser in a strict package (docs/70 phase 4c part 21, D1393)

With async generic instances (D1391) and protected members (D1392) lowered from the typed IR, `astOnlyShapesMsil`, the predicate that kept the AST monomorphiser for a file declaring a `protected` type or an async generic, is deleted: every strict MSIL package skips it. `lyric-ui` builds in strict mode. The #1939 un-annotated lambda parameter diagnostic stays until the AST lowering of a body the typed IR took goes (#8613): the lambda itself lowers from TIR.
