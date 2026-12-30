# `==` through a type parameter at tuples, unions, distinct types and arrays (#10245)

A generic `==` bound to a tuple, union, distinct type or array, alone or inside a generic record, now compares part by part on every target.
It printed `false` for equal values on `--target dotnet` and did not build on native. A generic `toString` that needed a renderer no concrete
site had asked for now builds on `--target dotnet`, and native compares two tuples with `==`. Decision D1648.

A renderer written for another package's generic can now name a `List`, `Map` or `Set` its own file does not import, and
the JVM asks for the renderer of a collection at all: it printed the host's `[App.P@1f]` for one in a generic body
(#8652).
