# Importing an alias no longer requires importing its target's types (docs/70 §4.4, #8894)

`import P.{Apply}` of a function or generic alias compiles on all targets, including when the target names a type of a package the importer does not import (D1614).
