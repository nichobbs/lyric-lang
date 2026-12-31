# A missing extern class is T0245, not an internal error (#10581)

Constructing or reading a member of a generic `extern type` whose class the
build cannot find, and an `@externTarget` on such a class compiled for the JVM,
report T0245 naming the class instead of I0002 or a JVM stack map error.
