# JVM host resolver marks public fields (docs/70 phase 3c, D1154)

`JvmMemberSigDesc.isField` and the `ExternMemberSig.isField` of `Jvm.Bridge.resolveMemberSigs` mark a public field of a JDK class, so `tk.ttype = 7` on an `extern type` of `java.io.StreamTokenizer` builds (a host field set) instead of an I0002 "no setter or public field" on either path. Found in the 4b part 9 inventory ("host field assignment gives I0002").
