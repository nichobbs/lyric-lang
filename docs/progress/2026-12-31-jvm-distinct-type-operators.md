# Operators on distinct types build on the JVM (#10580)

`==`, the derived comparisons and arithmetic, and compound assignment on a distinct type now build on `--target jvm` for every underlying type (D1691). `equality_self_test.l` runs on the JVM as well as on dotnet, with cases for distinct `String`, `Char`, `Bool`, `UInt`, `ULong`, `Byte` and a distinct type over a distinct type. `op=` on a distinct `String` or nested distinct type is covered on the JVM only (`distinct_compound_jvm_self_test.l`): dotnet rejects both (#10610).
