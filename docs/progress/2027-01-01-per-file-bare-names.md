# A bare name means what its file imports (#8690)

Two files of a package may import one bare name, or rename to one name, from
different packages.  Each use means what its own file imports, on every target
(D1702).
