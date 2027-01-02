# `Std.RegexSafe.tryMatchOne` returns a portable `Match` record (#10620, #10621)

`tryMatchOne` returns `Std.Regex.Match` on dotnet, the JVM and native, and a pattern or replacement that mentions a
time-out is no longer classified as `TimedOut` (D1736).
