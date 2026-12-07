# MSIL via-TIR: fixtures for a `return` and `?` in nested operand positions (D1169)

docs/70 phase 4c, part 10, slice 3. No compiler change.

- `propagate_operand_nested.l`: a `?` in an interpolation part and in an element assignment behind other operands, identical on both lowerings, 5 of 5 functions from TIR.
- `propagate_operand_return.l` (new `check_tir_correct` in `msil-via-tir-e2e.sh`): a `return` in an `if` branch and in a `match` arm that is an operand behind another operand. The AST lowering emits invalid IL for both (`InvalidProgramException`); the TIR lowering binds the operands ahead of it to locals (D1169) and prints the specified output, 6 of 6 functions from TIR. These are pre-existing defects of the AST lowering the TIR replaces, so the fixture pins the TIR result rather than a both-ways comparison.
