# D1507 - lyric-ws: opt-in permessage-deflate with no context takeover (#9366)

**Status:** accepted. Reverses D795 item 1 (permessage-deflate unsupported, no negotiation) and resolves docs/73 question 7 the other way; D795 item 2 (the Autobahn nightly) stands.

## Context

D795 declined permessage-deflate because it assumed RFC 7692 needs a streaming raw DEFLATE with a sliding window carried from message to message. It does not have to: section 7.1.1.1 lets a server answer an offer with `server_no_context_takeover` and `client_no_context_takeover` (the second even if the client did not offer it), after which neither side keeps a window and every message is an independent DEFLATE stream.

## Decision

1. **`WsServerOptions.compression`** (default `false`, so nothing changes for existing servers) and **`compressionMinBytes`** (default 128). With compression on, `Ws.Handshake.negotiatePerMessageDeflate` accepts the first `permessage-deflate` offer it can honour and the `101` carries `Sec-WebSocket-Extensions: permessage-deflate; server_no_context_takeover; client_no_context_takeover`. It declines an offer with an unknown or repeated parameter, a parameter with a value it should not have, or `server_max_window_bits` below 15, because the compressor uses the whole 32 KiB window. `client_max_window_bits`, with or without a value, is accepted: the inflater reads any window.
2. **`Std.Zip.deflateRawSyncFlush` and `inflateRawUnterminated`.** `deflateRawSyncFlush` is the existing `deflate` with the blocks left non-final and an empty stored block (the sync flush) after them, its trailing 00 00 FF FF removed as RFC 7692 section 7.2.1 says; it keeps the stored-block fallback for data that does not shrink. `inflateRawUnterminated(data, maxOutput)` reads a stream that ends at a block boundary without a final block, so the receiver restores the four bytes and calls it. `maxOutput` is the decompression-bomb bound.
3. **Frames.** `Ws.Frame` accepts RSV1 on the first frame of a text or binary message only on a decoder built with `newFrameDecoderWithCompression`; it reports the (possibly fragmented) message as the new `FeCompressedMessage` event, still compressed and not UTF-8 checked, and `encodeCompressedMessage` builds an outbound RSV1 frame. RSV1 on a continuation or control frame, RSV2 and RSV3, and RSV1 without the extension remain protocol errors (1002).
4. **Kernel.** An inbound compressed message is inflated with `maxMessageSizeBytes` as the bound: a larger result closes the connection with 1009, DEFLATE that does not parse or text that is not UTF-8 with 1007, and `onError` is told. Outbound text and binary messages of at least `compressionMinBytes` that come out smaller are sent with RSV1; `send` compresses on the calling thread and `broadcast` compresses once, lazily, for every connection that negotiated the extension and sends the plain frame to the rest. Control frames are never compressed. The writer path of D792 and D1505 is unchanged: a compressed frame is one queued frame.

## Client side

`lyric-ws` has no WebSocket client, so nothing negotiates the extension from that side: only the server supports it (the README says so).

## Not done (follow-up: #10191)

Context takeover and the window-size parameters: they would need a streaming compressor and a window kept per connection, and the memory and CPU for it per idle connection, which this server's connection counts (1000 to 10 000) argue against. The cost is a weaker ratio on streams of small similar messages. The Autobahn compression cases (sections 12 and 13) wait for the nightly of D795.

## Verification

`ws_frame_tests.l` (RSV1 on first, continued and control frames, RSV2 and RSV3, a plain decoder, `encodeCompressedMessage`), `ws_handshake_tests.l` (the negotiation matrix) and `zip_tests.l` (the RFC 7692 section 7.2.3 vectors, including the BFINAL and stored forms, round trips, the output bound) run on every target. `ws_hardening_tests.l` drives a server over loopback on every target: the extension is answered only when enabled and acceptable, compressed and plain messages are read, replies above the threshold come back with RSV1, a split compressed message is reassembled, a bomb closes with 1009, junk with 1007, RSV1 on a Ping or without the extension with 1002, and a broadcast reaches a compressing and a plain client with the same text. `ws_compression_jvm_tests.l` checks the payload codec against `java.util.zip` in both directions (Java reads `deflateRawSyncFlush`; `inflateRawUnterminated` reads Java's sync-flushed dynamic-Huffman and stored output).
