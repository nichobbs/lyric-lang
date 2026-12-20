# A delegate parameter of a closed generic host member is the named delegate (D1477, docs/70 phase 4c part 26, #10135)

`List<int>.FindIndex` declared on `List`1[System.Int32]` now receives a
`Predicate<int>` instead of a `Func<int,bool>` (an `InvalidCastException` at run
time): the delegate's `!N` positions are closed with the declared type
arguments. `delegate_adapt.l` covers a function value and a lambda with a
value-type result; the D1474 note that such a delegate was untested is resolved.
