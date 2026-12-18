# lyric-ws permessage-deflate (#9366, D1507)

Opt-in permessage-deflate (`WsServerOptions.compression`) with no context takeover, so it needed whole-message `Std.Zip.deflateRawSyncFlush` and `inflateRawUnterminated` rather than a streaming compressor. Negotiation in `Ws.Handshake`, RSV1 and `FeCompressedMessage` in `Ws.Frame`, inflate with the `maxMessageSizeBytes` bound and compress-on-send (once per broadcast) in the kernel. Tests on dotnet, the JVM and native, plus an independent check against `java.util.zip` on the JVM. Autobahn 12 and 13 stay with the deferred nightly (D795 item 2).
