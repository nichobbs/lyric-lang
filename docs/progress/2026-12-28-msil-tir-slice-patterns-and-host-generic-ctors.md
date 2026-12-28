# MSIL: `for` patterns over slices and `.new()` on generic extern aliases build (#10046, #10047)

- `for (k, v) in s` over a `slice` of tuples, and `HostList.new()`
  on a generic extern alias, failed on `--target dotnet` with `I0004` since the
  AST body lowering was deleted. Both lower from the typed IR (D1610).
- `mapGet`, `m[k]` and `m[k] += v` on a `Map` with a tuple key or value
  failed the same way, and are fixed.
- The docs/70 phase 4c status text now says the AST body lowering is gone.
