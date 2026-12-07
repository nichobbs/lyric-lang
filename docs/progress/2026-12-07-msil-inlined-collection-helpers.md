# MSIL via-TIR: the inlined collection helpers are not instance fallbacks (D1202)

docs/70 phase 4c, part 10, slice 9. D1202: the instances of `newList`, `newListWithCapacity`, `newMap`, `tryGetValue`, `dictGetKeys` and `dictGetValues` (stdlib, host collections) are neither built nor counted; the lowering inlines them at every call site. This removes 77 of the 88 `a parameter or result that is a List or Dictionary host type` refusals of the corpus census; the remaining 11 are the user-declared `ListOf[T]` aliases of `TypedFfiDelegateSelfTest`, whose header the AST lowering types `object`.
