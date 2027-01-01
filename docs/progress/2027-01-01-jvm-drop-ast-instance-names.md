# The JVM stops matching instances of generics by AST names (#8894)

The AST monomorphiser is deleted (D1592), so the JVM's lookups of a generic instance by the name that pass would have given it (the spelling variants, the `__in__` aliases, the extern-type aliases and the overload ordinals) never matched. They are deleted: an instance is lowered from the typed IR in the unit that calls it, and a function is matched to its declaration by its declared name and descriptor.
