# Empty-list and generic-record restored defaults (#8076)

A `[]` default of a `List[T]` parameter builds, in one package and across a restored boundary. A method default that mentions its generic record's parameter (`o: in Option[T] = None`) is pinned on both targets. Of D1677's "not covered" list only `Self`-typed defaults remain, blocked on .NET by #10547.
