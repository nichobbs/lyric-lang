# Native wires (D1469, #10090)

`--target native` lowers a `wire` block: a global slot per member, `bootstrap` and the exposed accessors built from the `TWireDecl`, and `IoWire` calls lowered to calls of them. The D1446 refusal is removed. `native-via-tir-e2e.sh` runs four wire fixtures with ASan, including `bootstrap` run three times.
