# The compiler and stdlib no longer shadow imports by accident (#8784)

W0037 (D350) reported 26 declarations of the compiler and stdlib that hid a
name their package imports.  Duplicates of an imported function are deleted,
local helpers that differ are renamed, and the public names that shadow on
purpose (`Std.Random.Random`, `Std.HttpEngine.H2Conn`'s `feed` and `isFailed`)
carry a comment saying so.
