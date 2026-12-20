# Tir.Mono copies the arrays a generic body stores (docs/70 phase 3c, D1152)

`Lyric.Tir.Mono` wraps in `XArrayCopy` a value typed as a type parameter that an instance binds to an array and that reads a place, where the body stores or returns it, so `put[T](o: out T, v: in T)` at an array instance no longer aliases its argument. Found by `fixed_array_self_test.l` on the JVM once D1150 lowered array instances from TIR.
