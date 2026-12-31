# `.new()` on a generic extern type (#10588)

`val t: Tup[Int, String] = Tup.new(1, "b")` builds on .NET and the JVM.  The
forms that cannot be typed report T0272 where they gave an internal compiler
error (D1683).
