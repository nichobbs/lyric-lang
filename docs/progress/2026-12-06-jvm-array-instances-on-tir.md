# JVM via-TIR: instances at array types are found under Mono's spelling (docs/70 phase 3c, D1150)

`Jvm.TirLower.astTypeKey` spells `array[N,T]` as `ArrV<N>_<T>`, as `Lyric.Mono`'s `typeExprKey` does, so an instance of a generic function at an array type (`wrap[array[2,Int]]`) and its calls lower from TIR.
