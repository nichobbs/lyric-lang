# An import of a package that does not exist is an error (#10633)

`import Nope.Nothing` built with no diagnostic on every target.  A build and
`lyric prove` now report `T0279` at the import when no source, dependency or
standard library module provides the package for the target.
