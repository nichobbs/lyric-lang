# Verifier: sibling-file callees over the package's own types

- #10383: a function in another file of the package is applied by its contract when its signature names
  the package's own records, opaque types, unions, enums or distinct types (D1630). Imported packages'
  types are not applied yet.
