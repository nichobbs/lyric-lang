# D1695 - An aspect's `config` is a `config` block (#8715 M8)

**Status:** shipped.

## Context

docs/26 section 8 says an aspect's `config` fields read
`LYRIC_ASPECT_<NAME>_<FIELD>`.  The weaver wrote each default into the wrapper
as a literal, so the environment was never read, and a field with no default was
A0044 with a `panic` stub.

## Decision

The weave adds a module `config` block per aspect that wraps a function, holding
the fields whose type and default a `config` block takes, and the wrappers read
it.  Those blocks derive their variable names as `LYRIC_ASPECT_<NAME>_<FIELD>`
and otherwise behave as any `config` block.  Other fields keep their written
value; one with neither stays A0044.

`call.caller` is still not captured.
