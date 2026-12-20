# Unchecked host values take the type their use gives them (docs/70 phase 3c, D1155)

`Lyric.Tir.Build` types the operator or member an unchecked host value (docs/01 section 2.11) feeds from its position: `host() ?? d`, `host() + "y"` and `host().length` build instead of I0002 on the JVM. `Lyric.TypeChecker.stringBuiltinMemberType` exposes the checker's `String` member table for it. Found in the 4b part 9 inventory ("`val a = pa ?? "x"` with a host `String?` result gives I0002").
