# Package interfaces record `forall` postconditions over buffers (#10368)

A clause that indexes a `buffer[T]` (`result[i] == b[i]` inside a `forall`) was
left out of the package interface, because `contractCarriable` had no case for
buffer indexing. `Std.Buffer`'s generics were therefore `I0008` for a restored
consumer and their native records said `source_only`, so a native program that
used them compiled the whole standard library from source.

The interface now records those clauses (format 16 already encodes them). A
specialising consumer drops the quantified conjuncts from the run-time check,
as a source build does (docs/08 section 6.3). No format change.
