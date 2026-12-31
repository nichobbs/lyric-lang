# The weaver's `synSpan()` is removed (#8613)

Follow-up to D1707 (docs/70 phase 3b). Every node the aspect weaver builds now
takes a placeholder, its cause's positions with column 0, instead of the line 0
`noSourceSpan()`. `Lyric.Expand.respanGenerated` numbers these as before, so the
dotnet, JVM and native output of aspect-using programs is unchanged. A node the
respan does not visit (a type annotation or a parameter, or any woven node seen
by `lyric prove`, which does not respan) now points at the woven function.
