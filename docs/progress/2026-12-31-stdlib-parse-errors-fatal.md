# A standard-library source that does not parse fails the build (#8715 M10)

The .NET and JVM bridges dropped a bundled stdlib file with parse errors, and
with it every declaration in it, and built anyway.  Both now stop with the
parser's diagnostic, as the native backend already did for a package the build
reaches.
