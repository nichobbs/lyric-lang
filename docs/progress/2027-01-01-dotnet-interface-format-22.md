# `.NET` libraries need interface format 22 (#9272, D1696)

A `.NET` library whose package interface is older than format 22 is now I0014 at restore and build, because its slice and
generic interface method ABI differs. Shipped compiler assemblies and JVM libraries keep the format-16 minimum.
