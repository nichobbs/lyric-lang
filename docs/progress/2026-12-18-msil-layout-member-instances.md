# MSIL: a generic record member that renders its type parameter prints UInt and ULong unsigned (D1520, #10179)

`Box[UInt].label` calling `toString(self.value)` printed `3000000000u32` as `-1294967296` on `--target dotnet`: a reified `Box[UInt]` is `Box<int>`, so the erased member cannot tell the value was unsigned. `Tir.Mono` now gives such a layout member an instance per closed owner argument for MSIL as well (D1512's mechanism), and the erased member is left without a body when nothing erased calls it. `msil-via-tir/layoutmember.l` pins `Char`, `UInt`, `Byte` and `ULong` through a member.
