# Host generic type arguments compared by identity (#10656)

The checker compared the type arguments of a host generic type or method by rendered name, so two types of one name from
different packages counted as one. It now uses `typeIdentical`, which compares user types by symbol.
