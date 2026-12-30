# `Std.Regex` on `--target native`

A pure-Lyric engine (D1585) gives native `Std.Regex` and `Std.RegexSafe`, so `lyric-validation` builds natively.
`Std.Regex` also reports a .NET time-out as `TimedOut` (it was `InvalidPattern`, since .NET says "timed out").
- lyric-validation walks strings by code point, so `notBlank`, `email` and `isHttpUrl` answer alike on native and the managed targets; its tests run on native.
