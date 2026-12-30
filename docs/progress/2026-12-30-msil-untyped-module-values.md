# MSIL untyped module values take their type from the typed IR (#8894, D1669)

- The AST initialiser inference is deleted; annotated and unannotated module values read the typed declaration.
