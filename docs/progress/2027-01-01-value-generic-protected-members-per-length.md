# Members of value-generic protected types are specialised by the monomorphiser (#10574, D1690)

A member of a value-generic protected type can now pass its array to a value-generic function on dotnet and the JVM (it failed with I0004 / J0010). `Lyric.Tir.Mono` writes each member once per length, with the value parameters read as that length, and the MSIL and JVM lowerings lower those copies as ordinary members; their own value substitution is deleted. A value parameter no longer has to follow the type parameters, and a type may have more than one.
