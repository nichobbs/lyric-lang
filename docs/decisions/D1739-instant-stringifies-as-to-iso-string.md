# D1739: `toString` of a `Std.Time.Instant` is `toIsoString` on every target

**Status:** accepted. Closes #10719. Extends #8314.

## Context

The built-in `toString` of an `Instant` printed the .NET round-trip `"o"` form on dotnet (seven fraction digits),
java.time's form on the JVM and `Instant(epochNanos = 0)` on native.

## Decision

`toIsoString`'s canonical form (#8314) is the one form. The type checker renders a stringified `Instant` with
`Std.TimeHost.hostInstantToString`, as it renders records and unions (D282), so a record holding an `Instant` prints
the same text too. A `System.DateTime` extern type declared outside `Std.Time` keeps the round-trip format.

## Consequence

On dotnet, `toString` of an `Instant` no longer pads the fraction to seven digits.
