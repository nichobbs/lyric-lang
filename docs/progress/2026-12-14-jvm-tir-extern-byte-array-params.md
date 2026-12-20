# JVM: extern-interface members with a byte[] parameter lower from the typed IR (docs/70 phase 4b part 22, D1433)

The member keeps the host's `byte[]` slot and converts it to the boxed slice once on entry (`__lyricBoxBytes`). Other primitive array parameters, `inout` arrays and the host-builtin shape remain on #10051. Verified by `externbytes.l` (6 of 6) and `externbytesread.l`.
