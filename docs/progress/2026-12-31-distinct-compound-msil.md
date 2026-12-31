# `op=` on nested and `String` distinct types on dotnet (#10610)

A compound assignment to a variable or field whose distinct type wraps another
distinct type, or `String`, failed to build on `--target dotnet` (I0004). It now
unwraps every layer, applies the operator (concatenation for `String`), and wraps
the result back through each `from`.
