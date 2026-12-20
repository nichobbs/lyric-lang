# D1113: the JVM TIR lowering constructs and reads opaque types of its own package

Status: accepted (docs/70 phase 4b).

An opaque type's fields are private behind `$name()` accessors and its constructor takes the fields in declaration order.
The TIR lowering used to fall back for every construction and field read of such a type, which left 146 functions in the
standard library's string builder on the AST path in a typical bundle. A construction now lowers like a record's
(`new`, the field values in order, `<init>`), and a field read is `invokevirtual $name()`. Only an opaque type of the
lowered package qualifies: another package's opaque type, a copy, and an assignment to a field keep the fallback.
