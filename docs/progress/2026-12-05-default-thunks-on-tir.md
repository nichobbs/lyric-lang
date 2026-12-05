# TIR: the thunks of parameter defaults are TIR functions (docs/70 phase 3c, D1096)

`Pipeline.pipeTirSourceWithThunks` adds the functions `synthesizeDefaultThunks` writes to the source the TIR is built from, so the thunk of a public callable's parameter default is a typed function every backend lowers like any other (it was an AST-only "no TIR body" function on MSIL and the JVM).
