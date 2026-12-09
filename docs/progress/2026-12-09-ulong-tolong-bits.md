# 2026-12-09: toLong on a range subtype over ULong is `ULong.toLongBits` (D1279)

The builder names `toLong()` called directly on a range subtype or distinct type over `ULong` `ULong.toLongBits`; `Tir.Unsigned` turns it into the plain bit-pattern built-in and makes every other `ULong.toLong` the checked block, so the explicit `.value.toLong()` panics above `Long.MaxValue` as on the AST path. No backend change. See D1279.
