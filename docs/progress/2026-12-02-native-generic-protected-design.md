# Native: the generic protected types design and the strict census (D922)

The strict TIR fallback report is `none` for every native-platform CI script of the last green run; generic protected types (`Store[Int]`) are the one known fallback left. D922 records why they cannot join the TIR path by registering the layout alone (instances are lowered by the AST `ensureFnInst`, which only an AST call site triggers) and the three-piece design that does (#9635). No compiler change.
