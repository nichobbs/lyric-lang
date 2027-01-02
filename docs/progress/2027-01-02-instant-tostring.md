# `toString` of a `Std.Time.Instant` is the same on every target (#10719)

It is `toIsoString`'s form (D1739). `datetime_tostring_self_test.l` now runs on the JVM and native as well as dotnet.
