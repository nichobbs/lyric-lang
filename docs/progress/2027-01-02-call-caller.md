# `call.caller` in aspects (#8715)

An aspect can read `call.caller`, the `Option[SourceLoc]` of the direct call
that entered the function it wraps (D1720, `Std.SourceLoc`), on every target.
This was the last open item of #8715.
