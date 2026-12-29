# JVM plugin payloads keep the JVM's logging off the protocol channel (#10400)

`Std.Plugin` starts a `jvm` payload with `-Xlog:all=off:stdout -Xlog:all=warning:stderr`, because HotSpot writes its
warnings to stdout, which carries the plugin protocol. A JSON-RPC response that does not parse is now quoted (first 200
characters) in the call's error.
