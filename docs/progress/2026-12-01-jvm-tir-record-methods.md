# The JVM lowers record-body methods from TIR (docs/70 phase 4b, D945)

- **Slice 13 (D945).** Instance methods declared in a record's body are lowered from TIR (`this` in slot 0, calls through `invokevirtual` resolved from the `<class>#<method>` registry), spliced into the record's class after `lowerRecord`. Generic records, `impl` members and interface methods are the next slices.
