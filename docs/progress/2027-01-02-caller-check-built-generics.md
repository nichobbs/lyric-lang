# Caller-side checks for generic functions of built libraries (#10393)

A call of a generic function of a built library now checks its `requires:` at the caller and names the caller's line and
the clause's declaration site. The library's generic precondition and body entries are called with the call's type
arguments, and an interface's precondition-entry clause texts now carry the declaration site, which a specialisation made
from the interface could not otherwise know.
