# The JVM lowers record-body methods, `impl` members and interface calls from TIR (docs/70 phase 4b, D945, D946)

- **Slice 13 (D945).** Instance methods declared in a record's body are lowered from TIR (`this` in slot 0, calls through `invokevirtual` resolved from the `<class>#<method>` registry), spliced into the record's class after `lowerRecord`. Generic records, `impl` members and interface methods are the next slices.
- **Slice 14 (D946).** `impl` members (instance methods of the target class, bridges built from the same descriptor), interface-typed values, `CvUpcast`, and `invokeinterface` for non-generic interface calls; a `dupMethods` guard for method names two members of the unit share.
