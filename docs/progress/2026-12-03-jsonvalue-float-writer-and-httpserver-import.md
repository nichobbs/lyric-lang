# `Std.JsonValue` keeps a whole-number float distinguishable; `Std.HttpServer` imports beside it (#9069)

- Item 3: `writeValue(JFloat(2.0))` is `2.0` on every target and reads back as `JFloat` (D1063).
- Item 5: the `JObject` clash on the JVM was the old JDK kernel of `Std.HttpServer`, deleted in D789; a regression suite now imports both modules (D1065).
