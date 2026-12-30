# The stage-0 workaround for a bare `None` arm is gone (#9630)

The stage-0 seed (v0.7.19) carries the D951 fix, so `lyric-compiler/jvm/codegen/06_items.l` writes `case None -> None`
again and `noHostMember()` is deleted.
