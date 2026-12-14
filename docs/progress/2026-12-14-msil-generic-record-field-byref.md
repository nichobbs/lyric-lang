# MSIL typed-IR lowering: a field of a generic record passed by reference (docs/70 phase 4c part 23, D1425)

`inout` and `out` arguments that are fields of a generic record take the address of the field of the closed instance (`MLdfldaGeneric`), so they lower from the typed IR. Tracked in #10043.
