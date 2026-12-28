# The pipeline's specialisation re-check is deleted (docs/70 phase 3c, #8613)

No backend has read an AST specialisation since D1590. The specialisation re-check in the middle end, the recomputation of checker sites for other packages' specialised bodies, and the generic functions the JVM bridge collected for the monomorphiser are deleted (D1591). `Lyric.Mono`'s engine goes in a following slice.
