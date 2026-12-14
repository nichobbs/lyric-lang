# MSIL: value-generic type instances, `array.toSlice` of class elements and Long array indexes lower from the typed IR (docs/70 phase 4c part 22, D1413)

`Ints[3]`-style instances map to the declaration's one CLR class (value arguments erased), so the value-generic record and dotted-function self-tests lower fully from the typed IR; `toSlice` of an array of records or unions and an array element compound assignment through a `Long` or `Byte` index lower too. The rest of #10045 (protected value generics, buffers of arrays, equality and zero values of some element types) is open.
