# The arity of a closed generic host type is read from its head (D1476, docs/70 phase 4c part 26, #10131)

`genericArityOfName` summed the digits after the last backtick of a type name,
so `List`1[System.Int32]` had arity 132 and the extern wrappers of a closed
`List<int>` (constructor, `Add`, `get_Count`) were emitted against the open
`List`1` with concrete signatures: `BadImageFormatException` at load. The
instantiation suffix is now stripped before the arity is read. Fixture:
`msil-via-tir/externgeneric_closed.l`. A delegate parameter with a value-type
result on such a member (`FindIndex(Predicate<int>)`) is still open.
