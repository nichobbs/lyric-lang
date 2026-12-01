#!/usr/bin/env bash
# Tests scripts/lib/download-retry.sh against a local stub HTTP server that
# answers with scripted statuses: a 429 then success, a Retry-After, a 404 that
# must not be retried, and a 503 that outlasts the attempts.  Nothing here
# touches the network beyond 127.0.0.1.
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
# shellcheck source=../lib/download-retry.sh
source "$REPO_ROOT/scripts/lib/download-retry.sh"

work="$(mktemp -d "${TMPDIR:-/tmp}/lyric-dl-test.XXXXXX")"
server_pid=""
cleanup() {
  [[ -n "$server_pid" ]] && kill "$server_pid" 2>/dev/null || true
  rm -rf "$work"
}
trap cleanup EXIT

# The stub: /ok serves "payload"; /wait answers 503 with Retry-After: 2 once; /flaky answers 429 (Retry-After: 0) twice,
# then serves; /busy always answers 503; anything else is 404.  Every request
# is appended to requests.log.
cat > "$work/stub.py" <<'PY'
import http.server, sys

log = open(sys.argv[1], "a", buffering=1)
flaky = {"left": 2}
waited = {"left": 1}

class H(http.server.BaseHTTPRequestHandler):
    def log_message(self, *a):
        pass

    def reply(self, status, body=b"", extra=None):
        self.send_response(status)
        for k, v in (extra or {}).items():
            self.send_header(k, v)
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def do_GET(self):
        log.write(self.path + "\n")
        if self.path == "/ok":
            self.reply(200, b"payload")
        elif self.path == "/flaky":
            if flaky["left"] > 0:
                flaky["left"] -= 1
                self.reply(429, b"slow down", {"Retry-After": "0"})
            else:
                self.reply(200, b"payload")
        elif self.path == "/wait":
            if waited["left"] > 0:
                waited["left"] -= 1
                self.reply(503, b"later", {"Retry-After": "2"})
            else:
                self.reply(200, b"payload")
        elif self.path == "/busy":
            self.reply(503, b"busy")
        else:
            self.reply(404, b"nope")

srv = http.server.HTTPServer(("127.0.0.1", 0), H)
print(srv.server_address[1], flush=True)
srv.serve_forever()
PY
: > "$work/requests.log"
python3 "$work/stub.py" "$work/requests.log" > "$work/port" &
server_pid=$!
for _ in $(seq 1 50); do [[ -s "$work/port" ]] && break; sleep 0.1; done
base="http://127.0.0.1:$(cat "$work/port")"

export LYRIC_DOWNLOAD_BASE_DELAY=0 LYRIC_DOWNLOAD_MAX_DELAY=0 LYRIC_DOWNLOAD_ATTEMPTS=4
fail() { echo "FAIL: $*" >&2; exit 1; }
count() { grep -c "^$1\$" "$work/requests.log" || true; }

rc=0; download_with_retry "$base/ok" "$work/out" 2>/dev/null || rc=$?
[[ "$rc" == "0" && "$(cat "$work/out")" == "payload" ]] || fail "plain download (rc=$rc)"
[[ "$(count /ok)" == "1" ]] || fail "plain download made $(count /ok) requests"

rc=0; download_with_retry "$base/flaky" "$work/out2" 2>"$work/err" || rc=$?
[[ "$rc" == "0" && "$(cat "$work/out2")" == "payload" ]] || fail "429 then success (rc=$rc)"
[[ "$(count /flaky)" == "3" ]] || fail "429 then success made $(count /flaky) requests, expected 3"
grep -q "HTTP 429" "$work/err" || fail "the retry log does not name HTTP 429"

start=$SECONDS
rc=0; download_with_retry "$base/wait" "$work/outw" 2>/dev/null || rc=$?
[[ "$rc" == "0" ]] || fail "Retry-After download (rc=$rc)"
[[ $((SECONDS - start)) -ge 2 ]] || fail "Retry-After: 2 was not honoured (waited $((SECONDS - start))s)"

rc=0; download_with_retry "$base/missing" "$work/out3" 2>"$work/err" || rc=$?
[[ "$rc" == "1" ]] || fail "404 should be a permanent failure (rc=$rc)"
[[ "$(count /missing)" == "1" ]] || fail "404 was requested $(count /missing) times, expected 1"
grep -q "HTTP 404" "$work/err" || fail "the failure does not name HTTP 404"
[[ ! -e "$work/out3" ]] || fail "a failed download left a file behind"

rc=0; download_with_retry "$base/busy" "$work/out4" 2>"$work/err" || rc=$?
[[ "$rc" == "2" ]] || fail "persistent 503 should give up with rc 2 (rc=$rc)"
[[ "$(count /busy)" == "4" ]] || fail "503 was requested $(count /busy) times, expected 4"
grep -q "gave up after 4 attempt" "$work/err" || fail "the final message does not say how many attempts were made"

# A refused connection is transient: retried, then rc 2.
rc=0; download_with_retry "http://127.0.0.1:1/x" "$work/out5" 2>"$work/err" || rc=$?
[[ "$rc" == "2" ]] || fail "refused connection should give up with rc 2 (rc=$rc)"

echo "download-retry-test: OK"
