# A clause naming `result` and `old(..)` on a restored generic is pinned on both targets (#9484 follow-up)

`generic_contract_cross_package` gains `bumped[T]` and `stalled[T]` (`ensures: result == old(n) + 1`) and a test that the satisfied clause returns and the violated one panics with `PostconditionViolated: Gc.Lib.stalled` on dotnet and the JVM, where the test entries consume the library through its contract metadata. It pins the round trip of a clause that names `result` and `old(..)` (D928, D958); no compiler change.
