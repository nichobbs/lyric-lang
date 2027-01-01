# Instantiated type declarations come from `Lyric.Tir.Mono` (#10408, D1705)

`instantiateTypeDecl` moved from `Lyric.Tir` into the monomorphiser, and the three backends' own parsers of per-length class names (`Ring__V3`) are replaced by `Lyric.Tir.Mono.perLengthDecl`. No behaviour change beyond a declared type name holding `__V` no longer being misread by native and MSIL.
