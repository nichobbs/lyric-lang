# A layout-instance type implements a generic interface (D1557, #10207)

`Box[UInt]` with `impl[T] Holder[T] for Box[T]` was refused on both backends (I0004 on dotnet, J0010 on the JVM). The dotnet instance class now implements the closed interface TypeSpec; the JVM instance class gets erased-slot bridges that unbox arguments and box the result. `layoutgeniface.l` pins records and unions on both targets.
