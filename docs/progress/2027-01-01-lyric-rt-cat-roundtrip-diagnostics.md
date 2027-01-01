# lyric-rt: a failed `cat` round trip says why (#8844)

The 256 KiB stdin/stdout round trip has failed twice on macOS (`cat` exiting non-zero with short
output; once through `lyric_process_pump`, once through `lyric_process_run`), and neither log had
`cat`'s own message. Both tests now print the exit code, the byte count and `cat`'s stderr when
this happens. The cause is not known and nothing in the runtime changed.
