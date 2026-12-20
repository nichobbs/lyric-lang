# 2026-12-16 - The accessor of an exposed @provided member or bind is callable (D1447, #10098)

`W.cfg()` for an exposed `@provided` member and `W.Port()` for an exposed `bind` are typed by the checker and the typed IR builder and linked on the JVM
(`registerStaticWireSig`, an accessor emitted by `lowerWire`); MSIL already emitted them. Fixtures: `jvm-via-tir/wires3.l`, `msil-via-tir/wire2.l`.
