#!/usr/bin/env sh
# install.sh — zero-prerequisite Lyric compiler installer
#
# Detects the current platform, downloads the appropriate standalone binary
# archive from the latest GitHub Release, and installs it to ~/.lyric/bin.
#
# Usage:
#   curl -fsSL https://raw.githubusercontent.com/nichobbs/lyric-lang/main/scripts/install.sh | sh
#   curl -fsSL ... | sh -s -- --version 0.1.0
#   curl -fsSL ... | sh -s -- --dir /usr/local/bin
#
# Options:
#   --version VERSION   Install a specific version (default: latest)
#   --dir DIR           Installation directory (default: ~/.lyric/bin)
#   --no-path           Skip PATH modification
#
# Requirements: curl or wget, tar (Linux/macOS), unzip (Windows/Git Bash)

set -eu

GITHUB_REPO="nichobbs/lyric-lang"
INSTALL_DIR="${HOME}/.lyric/bin"
VERSION=""
MODIFY_PATH=1

# ── Argument parsing ─────────────────────────────────────────────────────────

while [ $# -gt 0 ]; do
  case "$1" in
    --version)
      case "$2" in
        *[!0-9A-Za-z._+-]*|""|*..*) err "--version must be a valid semver string (e.g. 1.0.0)" ;;
        [0-9]*.[0-9]*.[0-9]*) VERSION="$2" ;;
        *) err "--version must be a semver string (e.g. 1.0.0)" ;;
      esac
      shift 2 ;;
    --dir)       INSTALL_DIR="$2"; shift 2 ;;
    --no-path)   MODIFY_PATH=0;    shift ;;
    *)           echo "unknown option: $1" >&2; exit 1 ;;
  esac
done

# ── Helpers ───────────────────────────────────────────────────────────────────

say() { printf '%s\n' "$*"; }
err() { printf 'error: %s\n' "$*" >&2; exit 1; }

need_cmd() {
  if ! command -v "$1" > /dev/null 2>&1; then
    err "required command not found: $1 — please install it and retry"
  fi
}

# Transient failures (curl: timeouts, HTTP 408/429/5xx, honouring Retry-After,
# with exponential backoff; wget: its non-fatal errors) are retried a bounded
# number of times; a 404 or any other client error fails at once.  The bytes are
# judged afterwards by the SHA-256 check, which is never retried.
download() {
  url="$1"; dest="$2"
  if command -v curl > /dev/null 2>&1; then
    curl --proto '=https' --tlsv1.2 -fsSL --retry 5 --retry-connrefused --retry-max-time 180 -o "$dest" "$url"
  elif command -v wget > /dev/null 2>&1; then
    wget --https-only -q --tries=5 --waitretry=30 -O "$dest" "$url"
  else
    err "neither curl nor wget found; install one and retry"
  fi
}

# Prints the lowercase SHA-256 hex digest of a file, using whichever of
# sha256sum (Linux/coreutils) or shasum -a 256 (macOS) is available —
# mirroring the curl/wget download fallback above.
sha256_of() {
  file="$1"
  if command -v sha256sum > /dev/null 2>&1; then
    sha256sum "$file" | awk '{print tolower($1)}'
  elif command -v shasum > /dev/null 2>&1; then
    shasum -a 256 "$file" | awk '{print tolower($1)}'
  else
    err "neither sha256sum nor shasum found; install one and retry"
  fi
}

# ── Platform detection ────────────────────────────────────────────────────────

detect_platform() {
  OS="$(uname -s 2>/dev/null || true)"
  ARCH="$(uname -m 2>/dev/null || true)"

  case "$OS" in
    Linux)
      case "$ARCH" in
        x86_64)  RID="linux-x64";  ARCHIVE_EXT="tar.gz" ;;
        aarch64) RID="linux-arm64"; ARCHIVE_EXT="tar.gz" ;;
        *)       err "unsupported Linux architecture: $ARCH" ;;
      esac
      ;;
    Darwin)
      case "$ARCH" in
        arm64)  RID="osx-arm64"; ARCHIVE_EXT="tar.gz" ;;
        x86_64) RID="osx-x64";   ARCHIVE_EXT="tar.gz" ;;
        *)      err "unsupported macOS architecture: $ARCH" ;;
      esac
      ;;
    MINGW*|MSYS*|CYGWIN*)
      RID="win-x64"; ARCHIVE_EXT="zip" ;;
    *)
      err "unsupported operating system: $OS"
      ;;
  esac
}

# ── Version resolution ────────────────────────────────────────────────────────

resolve_version() {
  if [ -z "$VERSION" ]; then
    say "Resolving latest Lyric release..."
    RELEASES_URL="https://api.github.com/repos/${GITHUB_REPO}/releases/latest"
    RELEASE_JSON="$(mktemp)"
    download "$RELEASES_URL" "$RELEASE_JSON"
    # Extract tag_name from JSON without requiring jq.
    VERSION="$(sed -n 's/.*"tag_name": *"v\([^"]*\)".*/\1/p' "$RELEASE_JSON" | head -1)"
    rm -f "$RELEASE_JSON"
    if [ -z "$VERSION" ]; then
      err "could not determine latest version from GitHub API"
    fi
  fi
  say "Installing Lyric ${VERSION} (${RID})"
}

# ── Download and install ──────────────────────────────────────────────────────

install_lyric() {
  ARCHIVE_NAME="lyric-${VERSION}-${RID}.${ARCHIVE_EXT}"
  DOWNLOAD_URL="https://github.com/${GITHUB_REPO}/releases/download/v${VERSION}/${ARCHIVE_NAME}"
  TMPDIR_INST="$(mktemp -d)"

  say "Downloading ${ARCHIVE_NAME}..."
  download "$DOWNLOAD_URL" "${TMPDIR_INST}/${ARCHIVE_NAME}"

  # Verify the downloaded archive against the release's SHASUMS256.txt
  # manifest (docs/22 §5.2). Fail closed: any download or parse failure,
  # a missing manifest entry for this archive, or a digest mismatch aborts
  # before extraction — never install unverified bytes.
  SHASUMS_URL="https://github.com/${GITHUB_REPO}/releases/download/v${VERSION}/SHASUMS256.txt"
  SHASUMS_FILE="${TMPDIR_INST}/SHASUMS256.txt"
  say "Verifying checksum..."
  # Wrapped in `if !` so a 404 (e.g. a release that predates SHASUMS256.txt
  # publishing) surfaces this message instead of set -e aborting on curl.
  if ! download "$SHASUMS_URL" "$SHASUMS_FILE" || [ ! -s "$SHASUMS_FILE" ]; then
    rm -rf "$TMPDIR_INST"
    err "failed to download SHASUMS256.txt from ${SHASUMS_URL} — releases published before checksum manifests existed cannot be verified; pass a newer --version"
  fi

  EXPECTED_HASH="$(awk -v name="$ARCHIVE_NAME" '{ sub(/^\*/, "", $2); if ($2 == name) print tolower($1) }' "$SHASUMS_FILE" | head -1)"
  if [ -z "$EXPECTED_HASH" ]; then
    rm -rf "$TMPDIR_INST"
    err "no SHASUMS256.txt entry for ${ARCHIVE_NAME}; aborting rather than installing an unverified archive"
  fi

  # Tool check up front: sha256_of's own err runs in a command-substitution
  # subshell below, where its exit would only empty ACTUAL_HASH instead of
  # stopping the script with the right message.
  if ! command -v sha256sum > /dev/null 2>&1 && ! command -v shasum > /dev/null 2>&1; then
    rm -rf "$TMPDIR_INST"
    err "neither sha256sum nor shasum found; install one and retry"
  fi
  ACTUAL_HASH="$(sha256_of "${TMPDIR_INST}/${ARCHIVE_NAME}")"
  if [ -z "$ACTUAL_HASH" ]; then
    rm -rf "$TMPDIR_INST"
    err "could not compute SHA-256 of ${ARCHIVE_NAME}"
  fi
  if [ "$ACTUAL_HASH" != "$EXPECTED_HASH" ]; then
    rm -rf "$TMPDIR_INST"
    err "checksum mismatch for ${ARCHIVE_NAME}: expected ${EXPECTED_HASH}, got ${ACTUAL_HASH}"
  fi
  say "Checksum OK."

  say "Extracting..."
  mkdir -p "$INSTALL_DIR"

  case "$ARCHIVE_EXT" in
    tar.gz)
      need_cmd tar
      tar -xzf "${TMPDIR_INST}/${ARCHIVE_NAME}" -C "$INSTALL_DIR"
      ;;
    zip)
      need_cmd unzip
      unzip -qo "${TMPDIR_INST}/${ARCHIVE_NAME}" -d "$INSTALL_DIR"
      ;;
  esac

  rm -rf "$TMPDIR_INST"

  # Ensure the binary is executable.
  LYRIC_BIN="${INSTALL_DIR}/lyric"
  if [ -f "${INSTALL_DIR}/lyric.exe" ]; then
    LYRIC_BIN="${INSTALL_DIR}/lyric.exe"
  fi
  chmod +x "$LYRIC_BIN" 2>/dev/null || true

  say "Installed: $LYRIC_BIN"
}

# ── PATH setup ────────────────────────────────────────────────────────────────

update_path() {
  [ "$MODIFY_PATH" -eq 0 ] && return
  SHELL_PROFILE=""
  case "${SHELL:-}" in
    */bash)  SHELL_PROFILE="${HOME}/.bashrc" ;;
    */zsh)   SHELL_PROFILE="${HOME}/.zshrc"  ;;
    */fish)  SHELL_PROFILE="${HOME}/.config/fish/config.fish" ;;
  esac

  # Check whether INSTALL_DIR is already in PATH.
  case ":${PATH}:" in
    *":${INSTALL_DIR}:"*) return ;;
  esac

  if [ -n "$SHELL_PROFILE" ]; then
    LINE=""
    if [ "${SHELL_PROFILE##*.}" = "fish" ]; then
      LINE="fish_add_path \"${INSTALL_DIR}\""
    else
      LINE="export PATH=\"${INSTALL_DIR}:\${PATH}\""
    fi
    printf '\n# Lyric compiler\n%s\n' "$LINE" >> "$SHELL_PROFILE"
    say "Added ${INSTALL_DIR} to PATH in ${SHELL_PROFILE}"
    say "(Restart your shell or run: source ${SHELL_PROFILE})"
  else
    say ""
    say "Add the following line to your shell profile to make 'lyric' available:"
    say "  export PATH=\"${INSTALL_DIR}:\${PATH}\""
  fi
}

# ── Verify installation ───────────────────────────────────────────────────────

verify() {
  LYRIC_BIN="${INSTALL_DIR}/lyric"
  if [ -f "${INSTALL_DIR}/lyric.exe" ]; then
    LYRIC_BIN="${INSTALL_DIR}/lyric.exe"
  fi
  if "$LYRIC_BIN" --version > /dev/null 2>&1; then
    say ""
    say "Lyric ${VERSION} installed successfully."
    say "Run 'lyric --help' to get started."
  else
    say ""
    say "Lyric ${VERSION} installed to ${LYRIC_BIN}."
    say "(Note: run verification skipped — the binary may require a shell restart.)"
  fi
}

# ── Main ──────────────────────────────────────────────────────────────────────

detect_platform
resolve_version
install_lyric
update_path
verify
