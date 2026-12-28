# D1576 — Native programs never let OpenSSL free its state at exit (#10349)

**Status:** shipped

The native TLS seam (`lyric-rt/src/lyric_tls.c`) initialises OpenSSL with
`OPENSSL_INIT_NO_ATEXIT` as its first call, so OpenSSL registers no
`OPENSSL_cleanup` exit handler.

## Why

A native program ends by returning from `main`, and `Web.serveTls` (like any
server here) never returns, so server threads are still inside handshakes,
reads and frees when `main` ends. OpenSSL's exit handler then freed the state
those threads were using. That is `lyric-web/tests/serve_tls_tests.l` aborting
with "double free or corruption" after every test had passed. A C program with
four server and four client threads returning from `main` mid-handshake crashed
238 times in 300 runs before this change (segfaults, "double free or
corruption", "invalid pointer") and 0 times in 300 after it.

## Alternatives

- Stopping and joining every server before exit: a program may legitimately
  exit while serving, so the runtime cannot require it.
- Ending the process with `_exit`: it would skip the flush of stdio and every
  other exit handler.

The memory OpenSSL would have freed is reclaimed by the kernel. If something
else in the process initialised OpenSSL first, its choice stands.
`lyric_tls_test.c` pins the rule: a child process checks, from an exit handler
registered before OpenSSL is first used, that a TLS context can still be made.
Schannel (Windows) has no equivalent.
