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

A field with no default whose variable is unset follows the `config` block rule
(docs/25, which docs/26 section 8 defers to): startup fails naming the field and
the variable.  A `from` instance reads its own name's variables, with its
overrides as the defaults.

A field with no default whose variable is unset follows the `config` block rule
(docs/25, which docs/26 section 8 defers to): startup fails naming the field and
the variable.  A `from` instance reads its own name's variables, with its
overrides as the defaults.

`call.caller` is still not captured.
