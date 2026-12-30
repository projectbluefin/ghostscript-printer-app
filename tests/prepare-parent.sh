#!/usr/bin/env bash
# `just prepare-parent` retries a failed runtime layer fetch a bounded number
# of times, and still fails when every attempt does.
set -euo pipefail
root="$(cd "$(dirname "$0")/.." && pwd)"
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
mkdir "$tmp/scripts"
cp "$root/Justfile" "$tmp/"
export COUNT="$tmp/count" PARENT_RETRY_DELAY=0

# Fails the first $FAIL_TIMES calls, then succeeds.
cat > "$tmp/scripts/fetch-runtime-parent.sh" <<'SCRIPT'
#!/usr/bin/env bash
count=$(( $(cat "$COUNT") + 1 ))
echo "$count" > "$COUNT"
[[ "$count" -gt "$FAIL_TIMES" ]]
SCRIPT

run_parent() { ( cd "$tmp" && just prepare-parent ); }

echo 0 > "$COUNT"
FAIL_TIMES=2 run_parent || { echo 'prepare-parent should succeed on the third attempt' >&2; exit 1; }
[[ $(cat "$COUNT") == 3 ]] || { echo "expected 3 attempts, got $(cat "$COUNT")" >&2; exit 1; }

echo 0 > "$COUNT"
if FAIL_TIMES=99 run_parent; then
    echo 'prepare-parent should fail after three failed attempts' >&2
    exit 1
fi
[[ $(cat "$COUNT") == 3 ]] || { echo "expected 3 attempts, got $(cat "$COUNT")" >&2; exit 1; }
echo 'OK: prepare-parent retry'
