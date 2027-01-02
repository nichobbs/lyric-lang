# Native lowers nullable value types

`--target native` now builds `Int?` and other value `T?` as a boxed value or `null` (D1733, #10629), instead of N0007.
