#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.."
script="$PWD/scripts/fsdk-pin.sh"
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
# Only the retry cases at the end wait between attempts.
export FSDK_PIN_RETRY_DELAYS=''
git -C "$tmp" init -q
git -C "$tmp" config uploadpack.allowAnySHA1InWant true
git -C "$tmp" config user.name 'Test'
git -C "$tmp" config user.email 'test@example.invalid'
mkdir -p "$tmp/elements"
ref=0123456789abcdef0123456789abcdef01234567
printf 'ref: freedesktop-sdk-26.08.4-3-g%s\n' "$ref" > "$tmp/elements/freedesktop-sdk.bst"
git -C "$tmp" add elements/freedesktop-sdk.bst
git -C "$tmp" commit -qm valid
commit="$(git -C "$tmp" rev-parse HEAD)"
[[ "$("$script" "$commit" "$tmp")" == "26.08.4 $ref" ]]
valid="$commit"
printf 'ref: invalid\n' > "$tmp/elements/freedesktop-sdk.bst"
git -C "$tmp" commit -qam invalid
commit="$(git -C "$tmp" rev-parse HEAD)"
if "$script" "$commit" "$tmp" > /dev/null 2>&1; then
  echo 'invalid FSDK ref was accepted' >&2
  exit 1
fi
git -C "$tmp" rm -q elements/freedesktop-sdk.bst
git -C "$tmp" commit -qm missing
commit="$(git -C "$tmp" rev-parse HEAD)"
if "$script" "$commit" "$tmp" > /dev/null 2>&1; then
  echo 'missing FSDK junction was accepted' >&2
  exit 1
fi

# A fetch that fails briefly is retried, and a lasting failure still fails after
# a bounded number of attempts. The stand-in git fails its first $FAIL_TIMES
# fetches as an outage does; the stand-in sleep only records its delay.
REAL_GIT="$(command -v git)"
export REAL_GIT COUNT="$tmp/count" SLEEPS="$tmp/sleeps"
mkdir "$tmp/bin"
cat > "$tmp/bin/git" <<'GIT'
#!/usr/bin/env bash
if [[ "${3:-}" == fetch ]]; then
  count=$(( $(< "$COUNT") + 1 ))
  echo "$count" > "$COUNT"
  if [[ "$count" -le "$FAIL_TIMES" ]]; then
    echo 'fatal: The requested URL returned error: 503' >&2
    exit 128
  fi
fi
exec "$REAL_GIT" "$@"
GIT
cat > "$tmp/bin/sleep" <<'SLEEP'
#!/usr/bin/env bash
echo "$1" >> "$SLEEPS"
SLEEP
chmod +x "$tmp/bin/git" "$tmp/bin/sleep"

# expect <case> <failing fetches> <exit code> <attempts> <delays>
expect() {
  local rc=0
  echo 0 > "$COUNT"
  : > "$SLEEPS"
  FAIL_TIMES="$2" PATH="$tmp/bin:$PATH" "$script" "$valid" "$tmp" \
    > "$tmp/out" 2> "$tmp/err" || rc=$?
  if [[ "$rc" -ne "$3" || "$(< "$COUNT")" -ne "$4" || "$(paste -sd' ' "$SLEEPS")" != "$5" ]]; then
    cat "$tmp/err" >&2
    echo "$1: exit $rc after $(< "$COUNT") attempt(s), expected exit $3 after $4 with delays '$5'" >&2
    exit 1
  fi
}

unset FSDK_PIN_RETRY_DELAYS
expect 'no outage' 0 0 1 ''
expect 'brief outage' 2 0 3 '2 5'
[[ "$(< "$tmp/out")" == "26.08.4 $ref" ]]
expect 'lasting outage' 99 128 4 '2 5 10'
[[ ! -s "$tmp/out" ]]
grep -q 'error: 503' "$tmp/err"
FSDK_PIN_RETRY_DELAYS='' expect 'retries disabled' 99 128 1 ''
FSDK_PIN_RETRY_DELAYS='2 soon' expect 'invalid delay' 0 2 0 ''
