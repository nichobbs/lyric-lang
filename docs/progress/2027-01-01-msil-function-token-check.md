# MSIL function token drift (#10671, #8894)

`val u: Unit = (())` no longer emits a `.cctor` the token pre-scan did not count, which had shifted every later method token.
The MSIL bridge now fails the build (I0051, D1715) when a predicted function token does not name its function.
