# JVM config, wire, interface and record classes from the typed IR

The JVM backend builds `config` holder classes, `wire` factory classes,
interface classes and record classes from the typed declarations instead of the
AST items. A range bound, a default and a field type of a `config` block come
from the typed declaration, so aliased field types need no AST alias
resolution. Record methods and an interface's abstract and default methods are
linked by member symbol. A `config`, `wire`, record or interface the typed IR
does not carry is a build error, not a class left out of the jar. Part of #8894
(docs/70 phase 4b).
