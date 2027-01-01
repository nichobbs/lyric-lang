# Host values in scalar `slice[T]` positions on dotnet (#9272)

An `@externTarget` wrapper declaring a `slice[T]` of scalars or strings over a
host member returning another enumerable (`List<T>`) handed that object back
typed as `T[]`: invalid IL, and a `NullReferenceException` at the next host
call. Every such value is now copied into a `T[]` where it crosses in (wrapper
results, including property getters, and `out` arguments of generic host types).
Where there is no point to convert at (`async` results, `Option` results, `out`
parameters of non-generic members) or the host shape cannot be copied (a map, a
non-enumerable), the build is F0015. The `IList` fallbacks behind the scalar
slice readers are gone: no valid program can produce a `List`-backed scalar
slice.
