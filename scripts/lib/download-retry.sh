#!/usr/bin/env bash
# download_with_retry URL DEST
#
# Downloads URL to DEST, retrying transient failures with bounded exponential
# backoff.  Sourced by scripts/bootstrap.sh; tested by
# scripts/ci/download-retry-test.sh.
#
# Retried: HTTP 429, 500, 502, 503, 504, and connections that fail to resolve,
# connect, complete or stay up (curl exit 6, 7, 18, 28, 35, 52, 55, 56; wget
# exit 4).  A Retry-After header (seconds) is honoured, up to
# LYRIC_DOWNLOAD_RETRY_AFTER_MAX.  Not retried: any other status (404, 403,
# ...) or error, which fail at once.  This function only fetches bytes; it
# never judges them, so a checksum mismatch is the caller's permanent failure.
#
# Environment (all optional):
#   LYRIC_DOWNLOAD_ATTEMPTS          total attempts                (5)
#   LYRIC_DOWNLOAD_BASE_DELAY        first backoff, seconds        (5)
#   LYRIC_DOWNLOAD_MAX_DELAY         backoff cap, seconds          (60)
#   LYRIC_DOWNLOAD_RETRY_AFTER_MAX   Retry-After cap, seconds      (120)
#   LYRIC_DOWNLOAD_MAX_TIME          per-attempt time limit, secs  (900)
#
# Returns 0 on success, 1 on a permanent failure, 2 when transient failures
# outlast the attempts.  The reason (with the URL and HTTP status) goes to
# stderr.

download_with_retry() {
  local url="$1" dest="$2"
  local max="${LYRIC_DOWNLOAD_ATTEMPTS:-5}"
  local base="${LYRIC_DOWNLOAD_BASE_DELAY:-5}"
  local cap="${LYRIC_DOWNLOAD_MAX_DELAY:-60}"
  local ra_cap="${LYRIC_DOWNLOAD_RETRY_AFTER_MAX:-120}"
  local max_time="${LYRIC_DOWNLOAD_MAX_TIME:-900}"
  local attempt=1 rc status reason transient retry_after backoff delay work
  work="$(mktemp -d "${TMPDIR:-/tmp}/lyric-dl.XXXXXX")" || return 1

  while true; do
    rm -f "$dest"
    : > "$work/headers"
    : > "$work/err"
    rc=0
    status=""
    transient=0
    if command -v curl >/dev/null 2>&1; then
      status="$(curl -sSL --connect-timeout 30 --max-time "$max_time" \
        -D "$work/headers" -o "$dest" -w '%{http_code}' "$url" 2>"$work/err")" || rc=$?
      if [[ "$rc" == "0" ]]; then
        case "$status" in
          200) rm -rf "$work"; return 0 ;;
          429|500|502|503|504) transient=1; reason="HTTP $status" ;;
          *) reason="HTTP $status" ;;
        esac
      else
        case "$rc" in
          6|7|18|28|35|52|55|56) transient=1 ;;
        esac
        reason="curl exit $rc: $(tr '\n' ' ' < "$work/err" | sed 's/ *$//')"
        [[ -n "$status" && "$status" != "000" ]] && reason="HTTP $status ($reason)"
      fi
    elif command -v wget >/dev/null 2>&1; then
      wget -S -O "$dest" "$url" 2>"$work/err" || rc=$?
      status="$(awk '/^ *HTTP\//{s=$2} END{print s}' "$work/err")"
      if [[ "$rc" == "0" ]]; then
        rm -rf "$work"
        return 0
      fi
      case "$status" in
        429|500|502|503|504) transient=1; reason="HTTP $status" ;;
        "") [[ "$rc" == "4" ]] && transient=1; reason="wget exit $rc (no HTTP response)" ;;
        *) reason="HTTP $status" ;;
      esac
      cp "$work/err" "$work/headers"
    else
      echo "download: neither curl nor wget found; cannot fetch $url" >&2
      rm -rf "$work"
      return 1
    fi

    if [[ "$transient" != "1" ]]; then
      echo "download: failed to fetch $url: $reason (not retried)" >&2
      rm -rf "$work"
      rm -f "$dest"
      return 1
    fi
    if [[ "$attempt" -ge "$max" ]]; then
      echo "download: failed to fetch $url: $reason (gave up after $attempt attempt(s))" >&2
      rm -rf "$work"
      rm -f "$dest"
      return 2
    fi

    backoff="$base"
    local i=1
    while [[ "$i" -lt "$attempt" && "$backoff" -lt "$cap" ]]; do
      backoff=$((backoff * 2))
      i=$((i + 1))
    done
    [[ "$backoff" -gt "$cap" ]] && backoff="$cap"
    retry_after="$(awk 'tolower($1)=="retry-after:"{v=$2} END{gsub(/\r/,"",v); print v}' "$work/headers")"
    case "$retry_after" in
      ''|*[!0-9]*) retry_after=0 ;;
    esac
    [[ "$retry_after" -gt "$ra_cap" ]] && retry_after="$ra_cap"
    delay="$backoff"
    [[ "$retry_after" -gt "$delay" ]] && delay="$retry_after"
    echo "download: $url: $reason (attempt $attempt of $max); retrying in ${delay}s" >&2
    sleep "$delay"
    attempt=$((attempt + 1))
  done
}
