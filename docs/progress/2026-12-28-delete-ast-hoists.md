# The AST `?` and `await` hoists are deleted

docs/70 phase 3c, #8613, D1593. `Lyric.Propagate`, `Lyric.AwaitHoist` and `Lyric.HoistEngine` are removed; F0020 is reported by the type checker and F0045/F0046 by the mode check. F0045 no longer fires for a `?` operand that is not a call to an `async func`.
