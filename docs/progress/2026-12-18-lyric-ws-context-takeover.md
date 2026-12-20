# lyric-ws permessage-deflate: sliding-window context takeover (#10191, D1522)

permessage-deflate now keeps a window per direction by default (`compressionContextTakeover`, `compressionWindowBits`, 12 bits), which shrinks a stream of small similar messages from about two thirds to under a tenth of its size at 8 KiB per connection. `Std.Zip` gains `deflateRawSyncFlushWith`, `inflateRawUnterminatedWith` and `slideWindow`; `Ws.Handshake.negotiateDeflateContext` negotiates the window sizes and takeover flags; the kernel keeps the windows and compresses and queues in one step per connection. Measurements, the negotiation rules and the independent `java.util.zip` checks are in D1522.

In practice the window floor is 9 bits: zlib-based clients cannot offer 8, so `compressionWindowBits = 8` only helps with clients that accept it.
