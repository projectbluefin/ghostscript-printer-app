#!/usr/bin/env bash
# `just verify` builds the image once, before the first check that uses it, and
# each of those checks still builds the image when it runs on its own.
set -euo pipefail
root="$(cd "$(dirname "$0")/.." && pwd)"
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
mkdir "$tmp/bin" "$tmp/tests"
cp "$root/Justfile" "$tmp/"
REAL_JUST="$(command -v just)"
export REAL_JUST CALLS="$tmp/calls"

fail() { echo "FAIL: $*" >&2; exit 1; }

# Records builds and skips the recipes that need the BuildStream graph or a
# real image; every other recipe runs from the copied Justfile.
cat > "$tmp/bin/just" <<'STUB'
#!/usr/bin/env bash
case "$1" in
  build) echo build >> "$CALLS" ;;
  validate|verify-cups-patch-chain|verify-no-devel|verify-slim) ;;
  *) exec "$REAL_JUST" "$@" ;;
esac
STUB
chmod +x "$tmp/bin/just"
export PATH="$tmp/bin:$PATH"

# Each stand-in keeps only the real script's build line.
for script in "$root"/tests/*.sh; do
  name="${script##*/}"
  {
    printf '#!/usr/bin/env bash\nset -euo pipefail\n'
    [[ "$script" -ef "$0" ]] || grep -E '^[^#]*just build$' "$script" || true
    printf 'echo %s >> "$CALLS"\n' "$name"
  } > "$tmp/tests/$name"
  chmod +x "$tmp/tests/$name"
done

cd "$tmp"
unset IMAGE_BUILT
: > "$CALLS"
just verify 2>/dev/null || fail 'just verify failed with stand-in checks'
builds="$(grep -c -x build "$CALLS" || true)"
[[ "$builds" == 1 ]] || fail "just verify built the image $builds times, expected 1"
[[ "$(head -n 1 "$CALLS")" == build ]] || fail 'just verify ran an image check before the build'
mapfile -t checks < <(grep -v -x build "$CALLS")
((${#checks[@]} > 0)) || fail 'just verify ran no image checks'

for name in "${checks[@]}"; do
  : > "$CALLS"
  "tests/$name"
  [[ "$(head -n 1 "$CALLS")" == build ]] || fail "$name on its own does not build the image first"
done
echo "OK: just verify builds the image once for ${#checks[@]} checks"
