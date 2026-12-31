# Restore: transitive dependency notes print from restore only (#10590)

`collectTransitiveNuget` and `collectTransitiveMaven` return their version-override notes instead
of printing them, so a build that only asks whether a restore is needed prints nothing and
`lyric restore` prints each note. A local dependency whose `lyric.toml` cannot be read or parsed
is now a `restore: warning:` naming the file and the entries left out, not skipped silently.
