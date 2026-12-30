# `case x is T` on an interface value builds for native (#10480)

`--target native` refused a type test of an interface value (N0007, "a match on a reference value"). It now compares
the value's vtable with the vtable of the tested type and binds the implementing object: a by-value record is read out
of the box the upcast put it in, a record with identity and a union are the instance itself.
`interface_type_test_self_test.l` covers all three on .NET, the JVM and native.
