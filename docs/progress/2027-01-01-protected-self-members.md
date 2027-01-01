# `Self` in a protected member (#10685)

A protected type's `entry` or `func` now reads the fields of a `Self` parameter and returns `Self`: its signature
in the body is the protected type, as a record method's is. It was I0001 (or T0070) before.
