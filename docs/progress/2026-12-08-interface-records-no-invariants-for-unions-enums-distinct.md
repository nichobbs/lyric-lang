# 2026-12-08: the interface records that unions, enums and distinct types declare no invariants (D1256)

A carried generic whose signature names a union, an enum or a distinct type of a restored package is no longer held back for "does not record its invariants": the producer records a complete, empty invariant set for those declarations. The restored-dependency fixture over `pub union Box[T]` is specialised in the consumer and the MSIL census finds a Tir.Mono instance for each AST specialisation copy. See D1256.
