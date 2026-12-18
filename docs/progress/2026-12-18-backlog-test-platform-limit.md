# The listen-backlog test adapts to the host's queue limit (#9369 follow-up)

`tcp_host_tests.l`'s 300-dial test (added with #9369) failed on the macOS native
job: macOS caps a listen queue at 128 (`kern.ipc.somaxconn`), so the 129th
connect timed out whatever the backlog asked for. The test now reads Linux's
`/proc/sys/net/core/somaxconn` and dials 300 connections when the host queues at
least that many (the case that fails with the old 128 backlog on the JVM), and 100
otherwise, never more than the platform will queue.
