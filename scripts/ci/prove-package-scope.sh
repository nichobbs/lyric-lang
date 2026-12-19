#!/usr/bin/env bash
# `lyric prove` on a package of several files (#8108): a `Result`/`Option`
# type a sibling file declares is not the standard library's, in both the
# single-file and the --manifest mode — whichever file of the package's
# build set declares it — while an unrelated sibling type leaves the
# standard library's modelled.
#
#   LYRIC_BIN=<lyric> bash scripts/ci/prove-package-scope.sh
set -euo pipefail
lyric_bin="${LYRIC_BIN:?LYRIC_BIN must name the lyric binary}"
lyric_bin="$(cd "$(dirname "$lyric_bin")" && pwd)/$(basename "$lyric_bin")"
root="$(cd "$(dirname "$0")/../.." && pwd)/examples/prove-package-scope"
log="$(mktemp)"
trap 'rm -f "$log"' EXIT

# `rejected` also requires a V0033 that comes from the sibling's type not
# being modelled as the standard library's, not just a failing exit: its
# field read, or the `==` on it, which the verifier compares only for types
# it knows (#8109).
expect() {
  local want="$1" label="$2"; shift 2
  local rc=0
  "$@" > "$log" 2>&1 || rc=$?
  if [ "$want" = proved ] && [ "$rc" -ne 0 ]; then
    echo "FAIL: $label: expected the proof to go through"; cat "$log"; exit 1
  fi
  # `unbuildable`: the build rejects the package (B0013), so prove refuses
  # it before proving anything (#8227).
  if [ "$want" = unbuildable ]; then
    if [ "$rc" -eq 0 ] || ! grep -q "error\[B0013\]" "$log" || ! grep -q "no proof obligation was attempted" "$log"; then
      echo "FAIL: $label: expected the build's B0013 and no proof"; cat "$log"; exit 1
    fi
  fi
  if [ "$want" = rejected ]; then
    if [ "$rc" -eq 0 ] || ! grep -Eq "V0033 error .*(a value the verifier does not model \(sort field\.isSome\)|an equality between values that may be or hold a function, compare by identity, or be of a type the verifier does not know)" "$log"; then
      echo "FAIL: $label: expected V0033 for the sibling's Option"; cat "$log"; exit 1
    fi
  fi
  echo "PASS: $label"
}

# shadow: a sibling in the same directory; nested: in a subdirectory of the
# package directory; filelist: an explicit file list across directories.
for case in shadow:src/p/b_logic.l nested:src/p/b_logic.l filelist:src/y/b_logic.l; do
  dir="${case%%:*}"
  file="${case#*:}"
  expect rejected "$dir, single file" "$lyric_bin" prove "$root/$dir/$file"
  expect rejected "$dir, --manifest" "$lyric_bin" prove --manifest "$root/$dir/lyric.toml"
done
# otherpkg: a file of the entry with another `package` line.  The build
# rejects the package (B0013), and so does prove, which proves nothing of a
# program that does not build (#8227).
expect unbuildable "otherpkg, single file" "$lyric_bin" prove "$root/otherpkg/src/p/b_logic.l"
expect unbuildable "otherpkg, --manifest" "$lyric_bin" prove --manifest "$root/otherpkg/lyric.toml"
# nestedmanifest: the package directory holds a project of its own, which
# the outer build still merges; found through the outer ancestor manifest.
expect rejected "nestedmanifest, single file" "$lyric_bin" prove "$root/nestedmanifest/src/p/inner/b_logic.l"
expect rejected "nestedmanifest, --manifest" "$lyric_bin" prove --manifest "$root/nestedmanifest/lyric.toml"
# outoftree: the manifest lists a file outside its own tree.  A single-file
# proof of that file cannot find the manifest (documented); --manifest sees
# the package and warns about the file.
expect rejected "outoftree, --manifest" "$lyric_bin" prove --manifest "$root/outoftree/proj/lyric.toml"
if ! grep -q "prove: warning: package 'P' lists .*shared/b_logic.l, outside" "$log"; then
  echo "FAIL: outoftree, --manifest: expected the outside-the-tree warning"; cat "$log"; exit 1
fi
echo "PASS: outoftree, --manifest warning"
# The workspace root above `proj` and `shared` lists `proj` as a member, whose
# manifest lists the file from outside its tree: a single-file proof cannot
# know the package it is built in.  It says so, names the manifest and the
# entry and points at --manifest, and proves nothing that depends on the
# package's types (V0033, scope not known) rather than guess it (#8188).
rc=0
"$lyric_bin" prove "$root/outoftree/shared/b_logic.l" > "$log" 2>&1 || rc=$?
if [ "$rc" -eq 0 ] || ! grep -q "V0033 error .*the package's other files, which are not all known" "$log"; then
  echo "FAIL: outoftree, single file: expected V0033 for the unknown package scope"; cat "$log"; exit 1
fi
if ! grep -q "prove: warning: .*outoftree/proj/lyric.toml lists .*shared/b_logic.l in package 'P' from outside its own tree" "$log" || ! grep -q "lyric prove --manifest .*outoftree/proj/lyric.toml" "$log"; then
  echo "FAIL: outoftree, single file: expected the out-of-tree warning naming the manifest and --manifest"; cat "$log"; exit 1
fi
echo "PASS: outoftree, single file refused with the manifest named"
expect proved "control, single file" "$lyric_bin" prove "$root/control/src/p/b_logic.l"
expect proved "control, --manifest" "$lyric_bin" prove --manifest "$root/control/lyric.toml"

# symlinks (#8188, D1503): a file reached through a symbolic link is built
# from its target's tree, so the manifest above the target applies and the
# sibling that declares its own `Option` is merged in.
tmp="$(mktemp -d)"
trap 'rm -f "$log"; rm -rf "$tmp"' EXIT
cp -R "$root/shadow" "$tmp/proj"
mkdir -p "$tmp/via"
ln -s "$tmp/proj/src/p/b_logic.l" "$tmp/via/linked_file.l"
ln -s "$tmp/proj/src/p" "$tmp/via/linked_dir"
expect rejected "symlinked file, single file" "$lyric_bin" prove "$tmp/via/linked_file.l"
expect rejected "symlinked directory, single file" "$lyric_bin" prove "$tmp/via/linked_dir/b_logic.l"
expect rejected "real path, single file" "$lyric_bin" prove "$tmp/proj/src/p/b_logic.l"
# A link does not turn a provable file into a rejected one: the same links
# into a package with no shadowing sibling are proved.
cp -R "$root/control" "$tmp/okproj"
ln -s "$tmp/okproj/src/p/b_logic.l" "$tmp/via/ok_file.l"
ln -s "$tmp/okproj/src/p" "$tmp/via/ok_dir"
expect proved "control, symlinked file, single file" "$lyric_bin" prove "$tmp/via/ok_file.l"
expect proved "control, symlinked directory, single file" "$lyric_bin" prove "$tmp/via/ok_dir/b_logic.l"
