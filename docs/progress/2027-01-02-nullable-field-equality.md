# `==` on values holding a `T?` (#10732)

`==`/`!=` on a record, union, tuple or generic record holding a `T?` passed the
checker and then failed to lower (`I0004`, `N0007`). The typed-IR builder now
compares a `T?` leaf as the `Option[T]` it converts to, on every target.

Also fixed: `--target native` refused `==` on a `List` whose elements are
records, unions, tuples or lists; it now compares them element by element, as
`contains` does.
