# D953 - The HTTP/2 frame decoder rejects a PUSH_PROMISE that promises stream 0

**Status:** accepted, implemented in `Std.HttpEngine.H2Frame` (#9481, #9548)

## Decision

The nightly `stage2-self-test` HTTP/2 fuzz long run failed with `serializeFrame requires frameFieldsWellFormed(frame)` (seeds 33201892 and 33401696): the decoder returned a frame that the serializer's precondition refuses. The one shape that differed was `PUSH_PROMISE` with a promised stream id of 0 (the reserved bit is masked, so `0x80000000` also reads as 0).

RFC 9113 §6.6 requires the promised stream identifier to be "a valid choice for the next stream sent by the sender", and §5.1.1 reserves stream 0 for the connection, never a stream. The precondition (`isNonZeroStreamId(promised)`) is therefore right and the decoder was too lenient. `parsePushPromiseFrame` now fails the connection with `PROTOCOL_ERROR`, the same class every other frame that names stream 0 illegally already gets (DATA, HEADERS, PRIORITY, RST_STREAM, PUSH_PROMISE's own stream id, CONTINUATION). Parity of the promised id and its relation to the highest id promised so far stay the connection layer's concern, since they need connection state.

No precondition was loosened.

## Tests

`http_h2frame_tests.l`: a promised id of 0, and one with only the reserved bit set, are connection `PROTOCOL_ERROR`s. `http_h2fuzz_tests.l`: the mutation property body is `frameMutationCase(seed)`, and a fixed-seed test replays 33201892 and 33401696 on every run.
