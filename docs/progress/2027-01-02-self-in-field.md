# `Self` in a field (#10697)

A field type naming `Self` is T0282 at the declaration. It used to pass the checker and fail later as an internal
compiler error (I0003) or an uninferable-type error.
