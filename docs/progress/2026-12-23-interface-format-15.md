**Package interface format 15: a library's aspect, wire and config templates work from a registry or JAR (docs/70 phase 5c, D1566, #10306).** The interface also records opaque types' fields and a method's written `Self` return, which the code generators needed to read those declarations from the interface. A consumer of a library built with an older format rebuilds and republishes it to use its templates.

Reading a field of, or calling `.copy` on, another package's opaque type is now T0102 or T0100 instead of an internal compiler error.
