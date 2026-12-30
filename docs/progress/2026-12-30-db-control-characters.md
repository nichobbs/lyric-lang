# `Lyric.Db` reads text holding control characters on .NET (#10374)

The .NET kernel's row encoder escaped only tab, line feed and carriage return, so any other character below 0x20 in a
value made the whole query fail with `PARSE_ERROR`. It now writes them as `\u00XX`, as the JVM kernel does. A SQLite
test reads every control character back on both targets.
