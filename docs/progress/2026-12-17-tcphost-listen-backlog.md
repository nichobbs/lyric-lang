# Std.TcpHost: a deeper default listen backlog and hostListenWithBacklog (#9369)

The JVM kernel passed a listen queue length of 128 to `ServerSocket` (native
passed 128 too, dotnet asked for SOMAXCONN), so 1000 clients dialling at once
lost connects on the JVM. `hostListen` now asks for 4096 on every target (the
operating system clamps it to `somaxconn`), and the new
`hostListenWithBacklog(host, port, backlog)` takes an explicit length (a value
below 1 means the default). `tcp_host_tests.l` dials 300 connections before the
first accept, with an 800 ms connect bound: it fails on the JVM with a backlog of
128 ("connect 129 failed") and passes on dotnet, the JVM and native.
