# Compiler bundle build: 35 minutes to 10, and it reports progress (#9852)

The MSIL lowering asked for each new method's RVA by serialising every method body emitted so
far (`methodBodyRvas(ctx.bodies)` at every `addMethodDef`), which is quadratic. `LoweringCtx`
now keeps a `BodyLayout` that lays out each body once. On the compiler bundle (one core of four,
`scripts/stage-selfhosted-compiler.sh`) lowering to PE went from about 26 minutes to 2.5 seconds
and the whole build to 9.4 minutes.

`LYRIC_TIMINGS=1` prints each phase of a dotnet project build on stderr; the staging script sets
it. What is left is mostly the type check, package by package (about 7.5 of the 9.4 minutes).
