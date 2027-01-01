# Members of a host `String` result on JVM (#10650)

On `--target jvm`, a host method that only `java.lang.String` has (`hashCode`, `codePointCount`) called on a host
`String` result was `I0002`, and a built-in `String` member on a static host result (`JString.valueOf(n).toUpper()`)
was `J0010`. The typed-IR builder now treats such a receiver as a `String` and converts it (`CvFromHost`) before the call.
