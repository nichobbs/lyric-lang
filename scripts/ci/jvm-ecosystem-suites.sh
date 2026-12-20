#!/usr/bin/env bash
# ---------------------------------------------------------------------------
# jvm-ecosystem-suites.sh — run the pure-Lyric ecosystem library suites on
# --target jvm, one `lyric test --manifest` each.  Only the libraries with a
# `[maven]` table (mail, grpc, db) are restored first.
#
#   bash scripts/ci/jvm-ecosystem-suites.sh
#
# Each suite's coverage:
#   storage     multi-package JVM project build, @cfg dotnet/jvm kernel split,
#               Storage.Kernel.Jvm and the Std.Json JVM kernel (#1444/#2669)
#   resilience  Resilience.Kernel.Jvm circuit breaker / retry (#5037)
#   mcp         client timeouts over real child processes (#7451)
#   health      runCheckIsolated's bounded-wait timeout enforcement + panic
#               isolation, both real on jvm now via Std.Task.runWithin (#7461)
#   generator-sdk  slice `.toArray()`, literal `String.split` (#7480, #7511)
#   web         Web.Kernel.Runtime over the shared Std.HttpServer driver, dispatch, aspects,
#               worker loop, TLS/mTLS round trip (#7578)
#   i18n        I18n.Kernel handle-based translation store, cross-package
#               bare-name resolution between the `I18n` and `I18n.Kernel`
#               sibling packages (#7458)
#   cache       InProcessCacheStore + FunctionCache/ItemCache aspect
#               weaving, pure Lyric with no extern boundary (#7483)
#   feature-flags  InProcessFlagStore, Flags.Registry, and the FlagGated/
#               FlagVariant aspect templates; fixed the JVM backend's
#               cross-package private-callee resolution gap the weaver's
#               `around` advice splicing exposed (`checkFlagName`, #7483)
#   mail        Mail's typed envelope, header-injection/attachment-size
#               guards and the SMTP/SES/SendGrid senders, exercised with every
#               provider feature active (`smtp,ses,sendgrid`); the Jakarta
#               Mail JARs are Maven-restored first (#7483, #7462)
#   mq          `Mq.messageFromJson` and the Idempotent/DeadLetter aspect
#               weaving over the in-process queue; an `[]` arm beside a
#               slice-typed arm of a `match` once failed class verification
#               (#7541)
#   proto       the protobuf wire codec; its IEEE 754 bit casts come from
#               Std.Math, which binds java.lang.Float/Double raw-bits methods
#
#   docker      the generated Docker API client, the tcp:// DOCKER_HOST path
#               and the Unix-socket fallback (Std.Http's JVM Unix-socket
#               transport, #8560) (#7511)
#   search      the request-deadline branch against a silent in-process
#               backend (`@cfg(target = "jvm")` test, #8571)
#   search-conformance  Testing.Conformance.Search against the Elasticsearch
#               and Meilisearch backends over HTTP, against stateful fakes
#               (lyric-search/conformance/); run serially after the parallel
#               suites by scripts/ci/search-conformance.sh, because the two
#               backends are built into the one lyric-search directory
#   jobs        InProcessJobScheduler (a `List[JobSpec]` queue field read back
#               through the erased ArrayList) and the Retryable aspect
#   session     InProcessSessionStore (`Map[String, Record]` values) and the
#               threaded concurrency suite
#   auth        JWT/API-key verification and the B'-mode `ValidateKey` aspect
#               (`__LyricBModeCallContext` on the JVM, #4600)
#   ws          frames, handshake, the WsSecurity aspects and the loopback
#               suites `Ws.WsE2eTests` and `Ws.WsHardeningTests`, which dial the pure-Lyric server over
#               Std.TcpHost (docs/73 S7a)
#   validation  the validator combinators and the ValidateInput/ValidateEmail
#               aspect templates, pure Lyric with no extern boundary (the
#               audit of docs/71 section 4 found it had no JVM run)
#   logging     Std.Logging's `LogLevel` enum beside the stdlib's
#               same-named `Std.Log.LogLevel` (type-scoped enum registry
#               keys are re-pointed per file)
#   db          Db.Kernel.Jvm over JDBC: the `@pN` -> `?` placeholder
#               translation, JDBC URL construction and the shared SQLite
#               suite (typed columns, transactions, error mapping) on
#               sqlite-jdbc; the PostgreSQL driver is Maven-restored with it
#               and checked for connect-failure mapping (#8932)
#   otel        OTLP/HTTP export through the JVM kernel (java.net.http) against
#               an in-process ServerSocket collector: path, content type,
#               headers, byte-exact protobuf body, 503 retry, deadline (#8953)
#   grpc        the pure-Lyric client and server (Grpc.Client, Grpc.Server,
#               docs/72 slices 6 and 8) over h2c and TLS and the Resilience-backed
#               rate limiter; lyric-grpc has no Maven dependency
#   grpc-interop  lyric-grpc/interop (docs/72 slice 10): the client against an
#               in-process grpc-java server (unary, server streaming, metadata,
#               deadlines, status mapping, early stream cancel, #8527 / #5409)
#               and the server driven by grpc-java as an independent client;
#               grpc-java is Maven-restored first
#
# Replaces one ci.yml step per library (ci.yml is at its size ceiling,
# scripts/ci/check-workflow-size.sh). Every suite runs even after a failure;
# the script fails if any did.
#
# The suites are independent (each builds into its own library directory;
# `web`'s Maven resolver build is serialized by manifest-jvm-maven-test.sh's
# lock), so they run LYRIC_JVM_SUITE_JOBS at a time (default 3). Run one after
# another they were the longest step of the JVM self-test jobs. Each
# suite's output goes to its own log, printed in suite order afterwards so the
# CI log stays readable.
# ---------------------------------------------------------------------------
set -uo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
cd "$REPO_ROOT"

max_jobs="${LYRIC_JVM_SUITE_JOBS:-3}"
if ! [[ "$max_jobs" =~ ^[1-9][0-9]*$ ]]; then
  echo "::error::LYRIC_JVM_SUITE_JOBS must be a positive integer, got '$max_jobs'" >&2
  exit 1
fi
libs=(storage resilience mcp health generator-sdk web i18n cache feature-flags mail mq proto docker grpc grpc-interop search jobs session auth ws logging db otel validation)
log_dir="$(mktemp -d)"
trap 'rm -rf "$log_dir"' EXIT

run_suite() {
  local lib="$1"
  # `mail` (Jakarta Mail, #7462), `grpc-interop` (grpc-java) and `db`
  # (sqlite-jdbc, PostgreSQL JDBC) need
  # their Maven dependencies restored first; the shared helper
  # installs mvn if missing, builds the resolver under the same lock as the
  # other Maven call sites (#7108), restores, then runs the suite.
  local manifest="lyric-$lib/lyric.toml"
  if [ "$lib" = "grpc-interop" ]; then
    manifest="lyric-grpc/interop/lyric.toml"
  fi
  local runner=(bash scripts/ci/self-test.sh --manifest "$manifest")
  case "$lib" in
    mail|grpc-interop|db)
      runner=(bash scripts/ci/manifest-jvm-maven-test.sh "$manifest")
      ;;
  esac
  local suite_args=()
  # `mail`'s provider backends (`smtp`/`ses`/`sendgrid`) are declared
  # behind their own `[features]` flags, off by default under
  # `--no-default-features`; activate all three so the suite exercises
  # every provider on this target, matching its `dotnet` default feature
  # set.
  local features="jvm"
  if [ "$lib" = "mail" ]; then
    features="jvm,smtp,ses,sendgrid"
  fi
  # `db`'s two drivers are features beside the kernel; both are compiled in,
  # as under the `dotnet` defaults.
  if [ "$lib" = "db" ]; then
    features="jvm,sqlite,postgres"
  fi
  # A manifest with no `[features]` table declares no feature to select
  # (`--features` naming one is F0050, #8362).
  local feature_args=(--no-default-features --features "$features")
  if ! grep -q '^\[features\]' "$manifest"; then
    feature_args=()
  fi
  # `search`'s features pick a backend (`elasticsearch` by default), not a
  # target, so it runs with its default feature set.
  if [ "$lib" = "search" ]; then
    feature_args=()
  fi
  # A HotSpot crash (#9573) leaves its hs_err log in the JVM's working
  # directory, which the job discards.  When LYRIC_JVM_HS_ERR_DIR names a
  # directory (ci.yml's compiler-self-tests-jvm-c does, and uploads it), the
  # grpc suites' JVMs write it there, one file per process.
  local jvm_opts="${JAVA_TOOL_OPTIONS:-}"
  case "$lib" in
    grpc|grpc-interop)
      if [ -n "${LYRIC_JVM_HS_ERR_DIR:-}" ]; then
        mkdir -p "$LYRIC_JVM_HS_ERR_DIR"
        jvm_opts="$jvm_opts -XX:ErrorFile=$LYRIC_JVM_HS_ERR_DIR/hs_err_${lib}_pid%p.log"
      fi
      ;;
  esac
  JAVA_TOOL_OPTIONS="$jvm_opts" "${runner[@]}" --target jvm "${feature_args[@]}" "${suite_args[@]}" \
    > "$log_dir/$lib.log" 2>&1
  echo $? > "$log_dir/$lib.rc"
}

running=0
for lib in "${libs[@]}"; do
  if [ "$running" -ge "$max_jobs" ]; then
    wait -n
    running=$((running - 1))
  fi
  # A start line per suite, so a hung suite is visible while the step runs;
  # the full output is printed in suite order once every suite has finished.
  echo "--- starting lyric-$lib (--target jvm)"
  run_suite "$lib" &
  running=$((running + 1))
done
wait

# Serial: it builds lyric-search once per backend, which the parallel `search`
# suite above reads.
echo "=== lyric-search conformance (--target jvm) ==="
search_conformance_rc=0
bash scripts/ci/search-conformance.sh --target jvm || search_conformance_rc=$?

failed=""
for lib in "${libs[@]}"; do
  echo "=== lyric-$lib (--target jvm) ==="
  cat "$log_dir/$lib.log"
  rc="$(cat "$log_dir/$lib.rc" 2>/dev/null || echo 1)"
  if [ "$rc" != "0" ]; then
    echo "::error::lyric-$lib suite failed on --target jvm"
    failed="$failed lyric-$lib"
  fi
done
if [ "$search_conformance_rc" != "0" ]; then
  echo "::error::lyric-search conformance suite failed on --target jvm"
  failed="$failed lyric-search-conformance"
fi
if [ -n "$failed" ]; then
  echo "JVM ecosystem suites failed:$failed" >&2
  exit 1
fi
