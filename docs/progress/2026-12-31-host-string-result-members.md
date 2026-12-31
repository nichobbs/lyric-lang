# Members and annotations of host `String` and scalar results (#10584)

A member used directly on a host `String` result (`s.ToString().length`,
`s.ToString().toUpper()`) is a `String` member; it was the internal error I0002.
A host `String` or scalar result used at a type it cannot have
(`val x: Int = s.ToString()`, `Option[String]`, a disagreeing overload such as
`val t: String = Math.Max(1, 2)`) is T0060 instead of the internal error I0003,
and a scalar result takes the widening its position needs
(`val x: Long = Math.Max(1, 2)`).
