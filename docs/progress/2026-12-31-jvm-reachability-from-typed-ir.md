# The JVM's last name-scope copy is gone (#9161)

Which bundled packages a `--target jvm` program calls is read from the symbols in the typed IR (D1704). `importAwareRegistry` and the AST call walk that used it are deleted.
