# The JVM backend emits union, enum, distinct and opaque classes from the typed IR (#8894)

These four kinds of class are now built from the typed declarations (`addTypeDeclClasses`), not from the AST items.
A distinct type's range and signedness are read from its underlying `Ty`, so the backend no longer folds range bounds
written on the declaration. Records, protected types and interfaces still walk the AST for their method bodies.
