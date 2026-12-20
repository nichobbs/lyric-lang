# D1096 - The thunks of parameter defaults are functions of the TIR

**Status:** shipped

Each defaulted parameter of a public callable is compiled into a thunk, `__lyric_default__<kind><owner><name><param types><param>(): <ParamType> { <default> }` (`synthesizeDefaultThunks`, #7827, D168), which the contract metadata names so a consumer that leaves the argument out calls the compiled thunk. The thunks are written into the file after the check, from `pipeCheckAndMono`, so the source the TIR is built from never held them: they were AST-only functions ("no TIR body", 397 over the compiler and stdlib closure on MSIL) and each backend had to lower them from the AST.

`Pipeline.pipeTirSourceWithThunks` (`pipeTirSource` is it with no thunks) adds them to the TIR source exactly where it adds the structural renderers and covariant helpers (D1034, D1037): the thunks are appended, the file is checked again over the same interner, and the thunks are built as ordinary typed functions with the AST path's names. A target that emits no contract metadata (native, `nativeIntrinsics`) gets none, as on the AST path. A file whose second check reports an error is built as it was. Pinned by the `thunks` fixture of `msil-via-tir-e2e.sh` and `jvm-via-tir-e2e.sh` (5 of 5 functions lowered from TIR on each).
