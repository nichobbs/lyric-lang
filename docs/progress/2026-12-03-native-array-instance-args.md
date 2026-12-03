# Native: generic instances over fixed arrays register from TIR (D1045)

Docs/70 phase 4a, #9370 item 1. `Cell[array[3, Int]]` and similar instances register with the array's layout, so their users lower from TIR instead of staying on the AST path.
