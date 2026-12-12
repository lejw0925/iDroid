#!/bin/sh
# SPDX-License-Identifier: GPL-3.0-or-later

# Checks the Go notices the app carries (scripts/go-notices.sh): the Go license in them is
# that of the toolchain that builds tools/fwprep. Its go.mod asks for a newer Go than
# Homebrew's, which keeps no LICENSE in GOROOT, so asking the repository root's go env fails
# where asking the module's works. The fixtures pin the standard and the Homebrew layout, a
# missing license, and a binary built by another Go; the last case builds the real module.
set -e
cd "$(dirname "$0")/../.."
OUT=build/apk-go-notices
rm -rf "$OUT" && mkdir -p "$OUT"

fail() { echo "apk-go-notices: $*" >&2; exit 1; }

# A go that answers with the fixture's toolchain: the script asks for GOROOT, GOVERSION and
# GOMODCACHE (go env), and for the Go version and modules of the binary (go version -m).
fake_go() { # BINDIR
  mkdir -p "$1"
  cat > "$1/go" <<'SH'
#!/bin/sh
[ "${1:-}" = -C ] && shift 2
case "${1:-}" in
  env)
    case "${2:-}" in
      GOROOT) printf '%s\n' "$FAKE_GOROOT" ;;
      GOVERSION) printf '%s\n' "$FAKE_GOVERSION" ;;
      GOMODCACHE) printf '%s\n' "$FAKE_GOMODCACHE" ;;
    esac ;;
  version)
    printf '%s: %s\n' "$FAKE_BIN" "$FAKE_BINGO"
    printf 'dep\texample.com/dep\tv1.0.0\n' ;;
esac
SH
  chmod +x "$1/go"
}

run() { # DIR GOROOT GOVERSION BINGO [FAILS]
  FAKE_GOROOT="$2" FAKE_GOVERSION="$3" FAKE_GOMODCACHE="$1/modcache" \
  FAKE_BIN="$1/fwprep" FAKE_BINGO="$4" PATH="$1/bin:$PATH" \
    scripts/go-notices.sh "$1/fwprep"
}

# The Go distribution's layout: GOROOT/LICENSE.
T="$OUT/standard"
mkdir -p "$T/go" "$T/modcache/example.com/dep@v1.0.0"
printf 'standard GOROOT license\n' > "$T/go/LICENSE"
printf 'dependency license\n' > "$T/modcache/example.com/dep@v1.0.0/LICENSE"
fake_go "$T/bin"
run "$T" "$T/go" go1.99.0 go1.99.0 > "$T/NOTICES" || fail "standard layout: go-notices.sh failed"
grep -qx '== Go 1.99.0' "$T/NOTICES" || fail "standard layout: wrong Go version"
grep -qx 'standard GOROOT license' "$T/NOTICES" || fail "standard layout: wrong Go license"
grep -qx '== example.com/dep v1.0.0' "$T/NOTICES" || fail "standard layout: no dependency notice"
grep -qx 'dependency license' "$T/NOTICES" || fail "standard layout: no dependency license"

# Homebrew's: GOROOT is the formula's libexec, whose LICENSE is beside it.
T="$OUT/homebrew"
mkdir -p "$T/go/libexec" "$T/go/bin" "$T/modcache/example.com/dep@v1.0.0"
printf 'homebrew formula license\n' > "$T/go/LICENSE"
printf '#!/bin/sh\n' > "$T/go/bin/go" && chmod +x "$T/go/bin/go"
printf 'dependency license\n' > "$T/modcache/example.com/dep@v1.0.0/LICENSE"
fake_go "$T/bin"
run "$T" "$T/go/libexec" go1.99.0 go1.99.0 > "$T/NOTICES" || fail "homebrew layout: go-notices.sh failed"
grep -qx 'homebrew formula license' "$T/NOTICES" || fail "homebrew layout: wrong Go license"

# Neither: no license, and no parent's either even where a libexec-like bin sits beside it.
T="$OUT/no-license"
mkdir -p "$T/go/libexec" "$T/go/bin"
printf '#!/bin/sh\n' > "$T/go/bin/go" && chmod +x "$T/go/bin/go"
fake_go "$T/bin"
if run "$T" "$T/go/libexec" go1.99.0 go1.99.0 > "$T/out" 2> "$T/err"; then
  fail "no license: go-notices.sh succeeded"
fi
grep -q 'no Go LICENSE' "$T/err" || fail "no license: no clear failure ($(cat "$T/err"))"

# A binary from another Go than the module builds with: its license would be another's.
T="$OUT/other-go"
mkdir -p "$T/go" "$T/modcache/example.com/dep@v1.0.0"
printf 'standard GOROOT license\n' > "$T/go/LICENSE"
printf 'dependency license\n' > "$T/modcache/example.com/dep@v1.0.0/LICENSE"
fake_go "$T/bin"
if run "$T" "$T/go" go1.98.0 go1.99.0 > "$T/out" 2> "$T/err"; then
  fail "other Go: go-notices.sh succeeded"
fi
grep -q 'go1.99.0' "$T/err" && grep -q 'go1.98.0' "$T/err" ||
  fail "other Go: no clear failure ($(cat "$T/err"))"

# The real module: the binary's own Go (go version -m) names the license, byte for byte.
echo "apk-go-notices: building tools/fwprep (host)"
scripts/build-fwprep.sh host
cp build/host/fwprep "$OUT/fwprep"
scripts/go-notices.sh "$OUT/fwprep" > "$OUT/NOTICES" || fail "real module: go-notices.sh failed"
GOMETA="$(go version -m "$OUT/fwprep" | sed -n '1s/^[^:]*: //p')"
grep -qx "== Go ${GOMETA#go}" "$OUT/NOTICES" || fail "real module: Go version is not $GOMETA"
GOROOT_MOD="$(go -C tools/fwprep env GOROOT)"
LICENSE_MOD="$GOROOT_MOD/LICENSE"
[ -f "$LICENSE_MOD" ] || LICENSE_MOD="$(dirname "$GOROOT_MOD")/LICENSE"
awk 'NR > 1 && /^== / { exit } NR > 1' "$OUT/NOTICES" | sed '$d' > "$OUT/go-license"
cmp -s "$OUT/go-license" "$LICENSE_MOD" || fail "real module: Go license is not $LICENSE_MOD"
grep -q '^== github.com/blacktop/go-apfs ' "$OUT/NOTICES" ||
  fail "real module: no dependency notice"
echo "apk-go-notices: ok"
