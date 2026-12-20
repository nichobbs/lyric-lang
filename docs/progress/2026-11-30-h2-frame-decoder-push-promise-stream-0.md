# The HTTP/2 frame decoder rejects a PUSH_PROMISE promising stream 0 (#9481, #9548)

The nightly stage-2 job had failed every night on the H2 frame-codec fuzz long run (`PreconditionViolated: Std.HttpEngine.H2Frame.serializeFrame requires frameFieldsWellFormed(frame)`, seeds 33201892 and 33401696). The mutation property re-serializes whatever the decoder accepts, and the decoder accepted a `PUSH_PROMISE` whose promised stream id decoded to 0, which `frameFieldsWellFormed` rightly refuses (RFC 9113 §6.6, §5.1.1).

- `parsePushPromiseFrame` (`lyric-stdlib/std/http_h2frame.l`) now fails the connection with `PROTOCOL_ERROR`; the serializer precondition is unchanged (D953).
- Regression: two unit cases in `http_h2frame_tests.l`, and `frameMutationCase` in `http_h2fuzz_tests.l` replayed at both failing seeds on every run.
- Note for replay: the mutation property adds 1000 to the base seed, so the reported seed 33201892 replays as `LYRIC_H2_FUZZ_SEED=33200892 LYRIC_H2_FUZZ_ITERS=1`.

## Verification

Installed toolchain with the dotnet stdlib bundle rebuilt from this tree (`lyric build --manifest lyric-stdlib/lyric.full.toml -o .../Lyric.Stdlib.dll`, copied over `lib/Lyric.Stdlib.dll`): `http_h2frame_tests.l` 72 of 72, `http_h2fuzz_tests.l` 21 of 21. Before the change both seeds failed with the reported message.
