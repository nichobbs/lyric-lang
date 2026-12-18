# D1522 - lyric-ws permessage-deflate keeps a sliding window per direction by default (#10191)

**Status:** accepted. Extends D1507, which shipped permessage-deflate with every message an independent DEFLATE stream.

## Context

#10191 asked for sliding-window context takeover and said to measure the gain against the per-connection cost before building. Measured on streams of 2000 to 3000 small JSON messages (chat lines, telemetry, JSON patches, 100 to 250 bytes), zlib at 15, 12 and 10 bits as the reference and `Std.Zip`'s own compressor for the numbers below:

| stream | independent messages | with a window, 12 bits | with a window, 8 bits |
|---|---|---|---|
| telemetry (Python zlib) | 81% of raw | 18% | n/a (10 bits: 19%) |
| chat | 77% | 16% | 20% (10 bits) |
| JSON patches | 74% | 13% | 14% (10 bits) |
| `Std.Zip`, a 338 KB chat-like stream | 63% (212 KB) | 9% (30 KB) | 10% (33 KB) |

A window makes such a stream about 5 to 7 times smaller, and almost all of it is kept with a 1 to 4 KiB window. The cost: two windows of `2^bits` bytes per connection (8 KiB at the default 12 bits, 8 MB at 1000 connections, 64 MB at 15 bits and 1000 connections for both directions together), and CPU: the history is re-indexed on every message, 0.35 to 0.43 ms per message at 12 bits (and 8), 0.95 ms at 15 bits, against 0.35 ms for an independent message, whose cost is dominated by the 32 K-entry hash table both modes allocate.

## Decision

1. **`Std.Zip`**: `deflateRawSyncFlushWith(data, history, windowBits)` (matches may refer into `history`, no distance beyond `2^windowBits`, the blocks hold `data` alone), `inflateRawUnterminatedWith(data, history, maxOutput)` (`maxOutput` bounds the message's own output) and `slideWindow(history, data, windowBits)` (the last `2^windowBits` bytes). The functions are stateless: the caller keeps the window, so a connection with no traffic costs nothing but the two byte slices.
2. **Negotiation** (`Ws.Handshake.negotiateDeflateContext(header, takeover, windowBits)`, RFC 7692 section 7.1): the server's window is the smaller of the configuration and a `server_max_window_bits` offer (echoed when offered; a smaller window needs no announcement because the client's inflater accepts any distance within 15 bits); `server_no_context_takeover` in the offer is obeyed and echoed; a client that offered `client_max_window_bits` (bare or valued) gets `client_max_window_bits=min(configuration, offer)` and keeps a window; a client that offered `client_no_context_takeover` is answered the same and the server keeps no window for it; a client that offered no `client_max_window_bits` is answered `client_no_context_takeover` (the server will not hold 32 KiB for it) unless the configured window is 15 bits. Offers of window sizes 8 to 15 are accepted; others are declined. `negotiatePerMessageDeflate` keeps its signature and means "no takeover".
3. **Options**: `WsServerOptions.compressionContextTakeover` (default `true`) and `compressionWindowBits` (default 12, invariant 8 to 15). Off, the behaviour of D1507 returns (independent messages, `server_no_context_takeover; client_no_context_takeover`).
4. **Ordering**: a message's compression and its place in the outbound queue are one step under a per-connection lock, so the window advances in the order frames are written; the window only moves for messages that are sent compressed (a message sent plain does not pass through the DEFLATE context, as in RFC 7692). The read loop advances its window by each message it inflates. A `broadcast` compresses once for the connections with no window of their own and the full window, and once per connection for the others.
5. **Not done**: Autobahn sections 12 and 13 stay with the nightly of D795, which does not exist yet.

## Verification

`Std.Zip` tests read zlib's own stream of three messages (at 15 bits) back message by message with a window, bound the output separately from the history, and round-trip 200 messages at 8, 9, 12 and 15 bits with a size check; `ws_handshake_tests.l` pins every negotiation outcome above; `ws_hardening_tests.l` runs a 60-message client against the server with a window in both directions (read back through the shared window, replies under a quarter of the plain size), a client that keeps no window, and a broadcast to a windowed and a stateless client together; `ws_compression_jvm_tests.l` checks both directions against `java.util.zip`: Java's one inflater reads the whole stream `Std.Zip` produced with a window, and `Std.Zip` reads, message by message with a window, what one Java deflater produced.
