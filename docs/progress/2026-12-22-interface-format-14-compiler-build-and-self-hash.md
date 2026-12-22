# Interface format 14: compiler build and self-hash (D1558, #10279)

Package interfaces are written at format 14: the header records the writing compiler's version (`IfHeader.compilerBuild`, shown by `lyric interface dump`), and the image ends in the SHA-256 of the bytes before it. Loading a restored artifact whose interface fails the hash is `I0013` on both targets (`linkage-restored-e2e.sh` for a DLL, `restored_packages_self_test.l` for a JAR). Readers still accept 8 to 14. The same-compiler fast path of #10279 is open: it needs a build identity that distinguishes development builds.
