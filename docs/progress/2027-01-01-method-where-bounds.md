# A method's `where` bounds (#10681, D1725)

Record, protected, interface and `impl` methods now carry their `where` bounds: a bound's method can be called in
the body, an unknown constraint is T0051, a violating call is T0108, an `impl` method without a clause takes the
interface's, and one that adds a bound is T0281.

The .NET backend casts a value of a method's or type's parameter to the bounding interface when a method calls
through it, and `lyric fmt` keeps a `where` clause on a body-less interface method (it dropped it).
