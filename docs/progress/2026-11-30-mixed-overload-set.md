# A non-generic function overloaded with generic ones builds on dotnet and the JVM (docs/70 phase 3c, D927)

## What shipped

- `Lyric.Mono` specialises `gen("a")` from the generic overload of a set that also holds a non-generic `gen(Int)` (#9444). Before, dotnet produced an `InvalidProgramException` and the JVM a `NoClassDefFoundError` for the type parameter, because the resolver read the generic overload's `x: T` as a conflict and bound the non-generic one.
- `mixed_overload_self_test.l` (dotnet and JVM) and a `mono_self_test.l` case pin it; native through TIR was already right and stays pinned by `overloads_mixed.l`.
