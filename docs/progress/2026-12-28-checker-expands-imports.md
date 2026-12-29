# The checker expands import aliases and renames (#8894, D1635)

Calls, values, patterns and `where` bounds written through `import ... as`,
a renamed import or a bare import's last segment are now typed by the checker
itself. Without `Lyric.AliasRewriter` many of them had no diagnostic and no
type. The rewriter still runs in the pipeline.

A type alias of a union or enum also qualifies its cases, in expressions and
patterns (`alias V = U`, `V.A(n)`, #10420), on dotnet, the JVM and native.
