# Proofs model sequence payloads and value-generic unions

A union payload may be a slice, array or buffer, and a union with value generic parameters is modelled, with array
lengths it sizes unknown (D1732). A pattern binding of a payload now carries its declared type's facts (width, range,
length). Records with `var` fields stay unmodelled, and `Float` payloads follow #8141 (#10592).
