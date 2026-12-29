# Native generic instances from the typed IR (#8894 slice 3, part 3)

The native backend lays out generic record, union and interface instances, and classifies by-value records, from
the typed declarations instead of AST type expressions (D1622).  A `Unit` or `Nat` field is now held by value.
`impl` targets and the removal of the native alias pass remain.
