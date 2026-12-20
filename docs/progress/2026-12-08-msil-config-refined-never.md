# MSIL typed-IR lowering: config fields, refined integers and `Never` function values (docs/70 phase 4c part 13, D1253)

`config` block fields read as static fields, `TRefined` integers and `CvUnrefine` lower as their base type, `func(): Never` is an `Action` as on the AST path, and the census excuses the dead `generic_carry.l` private-helper copy beside a carried instance. lyric-web and lyric-db have no fallback but the AST monomorphiser's copies; lyric-grpc is down to a range check, a slice through an erased function value and a host `Func` argument.
