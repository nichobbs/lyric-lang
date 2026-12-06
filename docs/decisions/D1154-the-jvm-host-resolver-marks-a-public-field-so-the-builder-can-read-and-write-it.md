# D1154 - The JVM host resolver marks a public field so the builder can read and write it

**Status:** shipped

The TIR builder reads and writes a host member through the signature the host resolver gives (`ExternMemberSig`): a property is a call of its getter or setter, and a public field, marked `isField`, is a field read or write (D478, D598). The .NET resolver marks its fields; the JVM resolver (`Jvm.Bridge`'s `resolveMemberSigs`, over `hostMemberSigDescsOfExternJvm`) found the public fields of a class (`JvmMemberSigDesc` for an `isProperty` lookup) but never said so, so the builder found "no setter or public field" for `tk.ttype = 7` on a `java.io.StreamTokenizer`, an I0002 that stopped the build on both the AST and the TIR path (a host field read was not affected: both field and property reads lower the same way). `JvmMemberSigDesc.isField` is set for a field and `resolveMemberSigs` passes it on, so the write is built as a host field set and a read as a host field get. Pinned by `auto_ffi_jvm_self_test.l` (a `StreamTokenizer.ttype` written and read on the JVM).

Not in this entry: a write of a host field is lowered from TIR by none of the backends yet; the JVM keeps it on the AST path with its stated reason.
