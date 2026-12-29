# native: `impl` of an imported type alias builds (#10454)

An `impl` whose target is another package's `pub alias` is named after the aliased type before the check, so the
typed IR and the backends agree on its members.  dotnet and JVM still refuse any `impl` for an imported record,
alias or not (#10456).
