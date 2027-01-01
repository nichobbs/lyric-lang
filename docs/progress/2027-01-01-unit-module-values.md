# Reading a `Unit` module value (#10670)

Reading a module value of type `Unit` now builds on every target: the read is `()` and takes no storage, and a
value that has a field is still read so its initialiser runs. The JVM no longer emits a field or a store for one
(it failed J008 in the class initialiser). Module initialisers with side effects not running on .NET and native
is tracked in #10701.
