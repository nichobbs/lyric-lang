# Windows native: h2 over TLS, listener refuse, and the lookup cap test (#9348, #9159)

- `lyric_tls_win32.c` takes a per-connection lock around `DecryptMessage` (finishing a post-handshake message before
  releasing it) and around `EncryptMessage` with its send, so an h2 server can read on one task and write on another.
  `alpnPreference` is `h2,http/1.1` on every target and `llvm_http_server_self_test.l` item C requires `h2`.
- `lyric_sock_listener_refuse` works on Windows: a listener's descriptor is an id that `lyric_sock_win32.c` maps to the
  socket, so the socket can be closed while the number stays taken.
- `lyric_resolve_lookup_hook` exists in `lyric_sock_win32.c`, and `test_resolve_inflight_cap` runs on both platforms.
- The shared `http_server_tests.l` suite (h2 cases included) passes on native since the h2 client role (D803), so
  `scripts/ci/native-backend-self-tests.sh` now runs it (#9350).
