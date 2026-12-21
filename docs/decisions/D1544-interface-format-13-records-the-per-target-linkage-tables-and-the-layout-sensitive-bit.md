# D1544: interface format 13 records the per-target linkage tables and the layout-sensitive bit (docs/70 phase 5b, §9.5)

**Status:** accepted; the format, codec, dump and reader API are implemented; no backend writes entries yet. Owner ruling of 2026-12-21: build it now; the owner schedules the release and the republish. The field shape was agreed with the session building the instance types of #10207 (D1525).

## Decision

1. **Format 13** (readers accept 8 to 13, the writer emits 13). The release that carries it cannot be read by a compiler older than it, so it needs the release and ecosystem republish of docs/70 §12.3; no published package version changes here.
2. **`IfAttrs.layoutSensitive`**: a ninth attribute flag (the flags are a variable-length integer, so bit 256 needs no new byte), set by the producer on a generic type declaration whose runtime carrier does not tell the layout of its arguments (D1525). It sits on the declaration, not in a table, because a consumer's fixpoint over restored types reads it for every generic type of the package, exported instance or not. A format 12 or older interface reads it as off.
3. **`Iface.linkage: List[IfLinkTable]`**, after the declarations: one table per target (`dotnet`, `jvm`, `native`) the artifact was emitted for, each a list of `IfLink { key, kind, owner, name, shape, flags }`.
   - `key`: the DefPath key of an exported or hidden-exported declaration, or, for an instance, the instance key `Tir.Mono` names it by (`symKey(sym)[<argument keys>]`).
   - `kind`: `IfLkFunc`, `IfLkType`, `IfLkField`, `IfLkValue` or `IfLkInstance`.
   - `owner`, `name`, `shape` are the target's: dotnet the CLR type FQN, member name and signature text (for an instance type, the field list `name:type;...` in declaration order); the JVM the internal class name, member name and descriptor; native an empty owner, the C symbol and an ABI tag. A union's `shape` lists the union class and its case classes.
   - `flags`: bit 0 hidden export, bit 1 instance, bit 2 an instance of a layout-sensitive type at a layout-divergent argument (`ifLinkHidden`, `ifLinkInstance`, `ifLinkLayoutSensitive`).
   - Tables are sorted by target and entries by key then kind, so one interface has one image.
4. **API**: `lookupLink(iface, target, kind, key)` reads an entry; `withLinkTable(iface, table)` replaces a target's table; `Lyric.IfaceBuild.withLinkageBytes(bytes, tables)` appends a backend's tables to the bytes the build produced, which is how a backend records names it only knows after emission. `lyric interface dump` prints the tables.
5. **Who writes entries.** Format 13 itself writes none. A backend fills its table once emitted (`withLinkageBytes`) and a consumer reads it with `lookupLink`; the MSIL and JVM backends' instance rows (a layout-sensitive instance's type and member functions, #10207) are the first writers, and replacing the reconstruction of names in the consumers (`D1208`'s host-class names, the JVM class-owner lookups of #7652, #7357, #6338) is the first reading. Both are follow-up slices of docs/70 phase 5b.

## Compatibility

An interface of format 8 to 12 is read as before and has no linkage. A consumer must treat a missing entry for a name it needs as "reconstruct as before" until a producer is known to write one; a layout-sensitive instance with no entry is the consumer's diagnostic (#10207), not a fallback.
