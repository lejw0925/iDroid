#!/bin/sh
# SPDX-License-Identifier: GPL-3.0-or-later

# The licenses of the firmware's preparation program (tools/fwprep, Go with cgo), for the
# app's license page (app/src/.../SettingsActivity): Go's own, from the toolchain the module
# builds with, and each module's, from the module cache. Prints them to standard output.
#   scripts/go-notices.sh BINARY
# BINARY is the built program, named relative to the repository (build/android/fwprep).
set -e
cd "$(dirname "$0")/.."
MODULE=tools/fwprep
BIN="${1:?usage: go-notices.sh BINARY}"
command -v go >/dev/null || { echo "go-notices.sh: needs Go (tools/fwprep/go.mod)" >&2; exit 1; }
# The toolchain is the module's, not the repository root's: tools/fwprep/go.mod asks for a
# newer Go than Homebrew's, which GOTOOLCHAIN=auto downloads, and Homebrew keeps the LICENSE
# beside libexec (its Cellar formula's root), where a Go distribution has it in GOROOT.
GOROOT_GO="$(go -C "$MODULE" env GOROOT)"
VERSION_GO="$(go -C "$MODULE" env GOVERSION)"
BINARY_GO="$(go version -m "$BIN" 2>/dev/null | sed -n '1s/^[^:]*: //p')"
[ -n "$BINARY_GO" ] || { echo "go-notices.sh: $BIN is not a Go program" >&2; exit 1; }
[ "$BINARY_GO" = "$VERSION_GO" ] || {
  echo "go-notices.sh: $BIN was built by $BINARY_GO, $MODULE builds with $VERSION_GO" >&2
  exit 1
}
LICENSE_GO="$GOROOT_GO/LICENSE"
if [ ! -f "$LICENSE_GO" ] && [ "$(basename "$GOROOT_GO")" = libexec ] &&
   [ -x "$(dirname "$GOROOT_GO")/bin/go" ] && [ -f "$(dirname "$GOROOT_GO")/LICENSE" ]; then
  LICENSE_GO="$(dirname "$GOROOT_GO")/LICENSE"
fi
[ -f "$LICENSE_GO" ] || {
  echo "go-notices.sh: no Go LICENSE for $VERSION_GO in $GOROOT_GO" >&2
  exit 1
}
MODS="$(go -C "$MODULE" env GOMODCACHE)"
echo "== Go ${VERSION_GO#go}"; cat "$LICENSE_GO"; echo
# The module cache writes a capital as "!" and the small letter.
go version -m "$BIN" | awk '$1 == "dep" { print $2, $3 }' | while read -r mod ver; do
  dir="$MODS/$(echo "$mod" | sed 's/[A-Z]/!&/g' | tr 'A-Z' 'a-z')@$ver"
  lic="$(ls "$dir"/LICENSE* "$dir"/LICENCE* "$dir"/COPYING* "$dir"/UNLICENSE* 2>/dev/null | head -1)"
  echo "== $mod $ver"
  if [ -n "$lic" ]; then cat "$lic"; else echo "(no license file: https://pkg.go.dev/$mod@$ver)"; fi
  echo
done
