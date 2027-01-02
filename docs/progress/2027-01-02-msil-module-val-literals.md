# MSIL decides module value initialisation once, from the typed declaration (#8894)

`Msil.Codegen.moduleValLiteralMsil` says whether a module value's initialiser folds into one instruction (an
`Int`, `UInt`, `Byte`, `Bool` or `Char` literal, or `()`). Initialiser hoisting, the token pre-scan and
emission all ask it, reading the typed declaration, and field types come from the same declaration. The three
separate AST literal checks and the codegen F0047 drift check are gone, since the two types can no longer
disagree.

A `Long` literal value (`val g: Long = 7`) is now computed by its initialiser method. Before, its static field
was never written, so another .NET assembly reading the field saw 0.
