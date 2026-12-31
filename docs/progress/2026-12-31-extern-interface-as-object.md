# An extern interface value is a `System.Object`; T0245 names only classes that cannot be found (#9068, #9095)

- The .NET metadata walk gave an interface no `System.Object` supertype, so an interface value had no `Object` member
  (T0120) and could not be passed as `System.Object` (T0043). It does now, as on the JVM.
- A member an interface takes from a non-generic base interface (`IDataReader.FieldCount`) is resolved by the code
  generator too.
- T0245 ("cannot find the type") no longer names a `lyric.native.*` pointer type, which no .NET reference declares, or
  a generic class whose arity suffix had been stripped. A body that fails for another reason reports that reason.
