# TIR: places carry their source span, and `throw` builds (D1000, #9605, #9606)

`TPlace` has a `span` (the source span of the `out`/`inout` argument or assignment target it was built from, no source for synthesised places), carried through Walk, Contracts, Mono and AwaitHoist, so native can raise N0024 at the argument. The builder builds a `throw` statement as `TsThrow` instead of an I0002, so native's N0007 for `throw` is reachable. Tests in `tir_build_self_test.l`.
