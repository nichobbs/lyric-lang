# Publishing checks the satellites on the feed (docs/76 §8.2 step 3)

`lyric publish` of a native library now downloads each pushed satellite back from the feed, into a folder of its own,
and compares its content hash with the index before pushing the main package. It waits up to
`LYRIC_PUBLISH_VERIFY_TIMEOUT` seconds (default 900) for the feed to serve them (`B0083`); different content is
`B0075`, which also catches a satellite an earlier publish of the same version left behind. `lyric publish --verify`
checks a published set without pushing anything. N-P4 (cross-compiled publishing of every triple) is still open.
