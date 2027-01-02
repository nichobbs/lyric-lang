# `call.caller` for generic and dot-named functions of a compiled library (#10715)

A direct call of a generic or dot-named function of a compiled library now reports the caller's position, as other direct
calls do, on .NET, the JVM and native. Weaving a dot-named function (`func Box.tell`) also works at all now: the weaver
called the generated targets by a single dotted name, which did not resolve (T0020).
