#!/usr/bin/env bash
# ---------------------------------------------------------------------------
# native-otlp-collector-e2e.sh: lyric-otel's tests on `--target native`, with a local collector for the live
# transport test, then a check of what the collector received.
#
#   LYRIC_BIN=<lyric> bash scripts/ci/native-otlp-collector-e2e.sh
# ---------------------------------------------------------------------------
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
cd "$REPO_ROOT"
: "${LYRIC_BIN:?LYRIC_BIN must name the lyric binary}"
work="$(mktemp -d)"
server=""
trap '[ -z "$server" ] || kill "$server" 2>/dev/null || true; rm -rf "$work"' EXIT

cat > "$work/collector.py" <<'PY'
import http.server, sys

class Collector(http.server.BaseHTTPRequestHandler):
    def do_POST(self):
        body = self.rfile.read(int(self.headers.get("Content-Length", "0")))
        with open(sys.argv[1], "a") as out:
            out.write("%s %s %d\n" % (self.path, self.headers.get("Content-Type"), len(body)))
        self.send_response(200)
        self.send_header("Content-Length", "0")
        self.end_headers()

    def log_message(self, *args):
        pass

server = http.server.HTTPServer(("127.0.0.1", 0), Collector)
with open(sys.argv[2], "w") as port:
    port.write(str(server.server_address[1]))
server.serve_forever()
PY

python3 -I "$work/collector.py" "$work/received" "$work/port" &
server=$!
for _ in $(seq 1 50); do
  [ -s "$work/port" ] && break
  sleep 0.1
done
[ -s "$work/port" ] || { echo "native-otlp-collector-e2e: FAILED: the collector did not start"; exit 1; }

LYRIC_OTEL_TEST_COLLECTOR_URL="http://127.0.0.1:$(cat "$work/port")" \
  "$LYRIC_BIN" test --target native --manifest lyric-otel/lyric.toml

grep -Eq '^/v1/traces application/x-protobuf [1-9][0-9]*$' "$work/received" \
  || { cat "$work/received" 2>/dev/null; echo "native-otlp-collector-e2e: FAILED: no trace export received"; exit 1; }
echo "native-otlp-collector-e2e: OK"
