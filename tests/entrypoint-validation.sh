#!/usr/bin/env bash
# Fail-closed checks for the web-administration knobs of
# files/container-entrypoint.sh. Every case here must be rejected before the
# entrypoint touches persistent state, so this runs on the host without the
# image; the accepted values are exercised against the real image by
# tests/core-appliance.sh. PRINTER_APP_LISTEN_HOSTNAME is also checked for the
# argument it adds to the PAPPL command line (see expect_argument below).
set -Eeuo pipefail

entrypoint="$(dirname "$0")/../files/container-entrypoint.sh"
failures=0

# expect_rejection <exit status> <diagnostic substring> NAME=VALUE...
expect_rejection() {
  local expected_status="$1" expected_message="$2"
  shift 2
  local output status
  set +e
  output="$(env -i PATH="$PATH" "$@" bash "$entrypoint" 2>&1 </dev/null)"
  status=$?
  set -e
  if [[ "$status" -ne "$expected_status" || "$output" != *"$expected_message"* ]]; then
    printf 'FAIL: %s exited %s (expected %s) with: %s\n' "$*" "$status" "$expected_status" "$output" >&2
    failures=$((failures + 1))
  else
    printf 'ok: %s -> %s\n' "$*" "$status"
  fi
}

expect_rejection 64 'PORT must be numeric' PORT=invalid

# Only allow-listed PAPPL server options are forwarded; pappl-retrofit would
# silently drop anything else, and no-tls / none weaken the appliance.
expect_rejection 64 "unsupported option 'no-tls'" PRINTER_APP_SERVER_OPTIONS=no-tls
expect_rejection 64 "unsupported option 'none'" PRINTER_APP_SERVER_OPTIONS=none
expect_rejection 64 "unsupported option 'web-remote'" PRINTER_APP_SERVER_OPTIONS=no-web-interface,web-remote
expect_rejection 64 'comma-separated list' PRINTER_APP_SERVER_OPTIONS=no-web-interface,
expect_rejection 64 'comma-separated list' PRINTER_APP_SERVER_OPTIONS='no-web-interface no-tls'
expect_rejection 64 'comma-separated list' PRINTER_APP_SERVER_OPTIONS='No-Web-Interface'

# A PAM service name is a file name under /etc/pam.d.
expect_rejection 64 'PRINTER_APP_AUTH_SERVICE must be a PAM service name' PRINTER_APP_AUTH_SERVICE=../shadow
expect_rejection 64 'PRINTER_APP_AUTH_SERVICE must be a PAM service name' PRINTER_APP_AUTH_SERVICE='login other'
expect_rejection 64 'PRINTER_APP_AUTH_SERVICE must be a PAM service name' PRINTER_APP_AUTH_SERVICE=-login
expect_rejection 64 'PRINTER_APP_AUTH_SERVICE must be a PAM service name' PRINTER_APP_AUTH_SERVICE='a=b'
# Until the base builds PAPPL with PAM every well-formed service is refused,
# including ones whose /etc/pam.d file exists (cups ships one).
expect_rejection 78 'PAPPL is built without PAM' PRINTER_APP_AUTH_SERVICE=cups
expect_rejection 78 'PAPPL is built without PAM' PRINTER_APP_AUTH_SERVICE=chairlift-printer
expect_rejection 78 'PAPPL is built without PAM' PRINTER_APP_AUTH_SERVICE=cups PRINTER_APP_ADMIN_GROUP=wheel

# A group is only meaningful once an auth service authenticates users, and
# PAPPL skips the group check entirely for a group it cannot resolve.
expect_rejection 64 'PRINTER_APP_ADMIN_GROUP must be a group name' PRINTER_APP_ADMIN_GROUP='bad;group'
expect_rejection 64 'PRINTER_APP_ADMIN_GROUP must be a group name' PRINTER_APP_ADMIN_GROUP='1admins'
expect_rejection 78 'PRINTER_APP_ADMIN_GROUP requires PRINTER_APP_AUTH_SERVICE' PRINTER_APP_ADMIN_GROUP=wheel

# Only localhost may restrict the listener; an address or any other name would
# be resolved by PAPPL and could widen or change what it binds.
expect_rejection 64 "PRINTER_APP_LISTEN_HOSTNAME supports only 'localhost'" PRINTER_APP_LISTEN_HOSTNAME=0.0.0.0
expect_rejection 64 "PRINTER_APP_LISTEN_HOSTNAME supports only 'localhost'" PRINTER_APP_LISTEN_HOSTNAME=127.0.0.1
expect_rejection 64 "PRINTER_APP_LISTEN_HOSTNAME supports only 'localhost'" PRINTER_APP_LISTEN_HOSTNAME=example.com

# Accepted values never reach the point of exiting, so check the PAPPL command
# line instead: run the entrypoint's validation prologue (up to the state setup)
# and its argument block (up to the server launch), sliced by marker so the
# real code runs, and print the resulting arguments one per line.
line_of() {
  local pattern="$1" line
  line="$(grep -n -E "$pattern" "$entrypoint" | head -n 1 | cut -d: -f1)"
  if [[ -z "${line:-}" ]]; then
    printf 'tests/entrypoint-validation.sh: no line matching %s in %s\n' "$pattern" "$entrypoint" >&2
    exit 1
  fi
  printf '%s\n' "$line"
}
prologue_end="$(line_of '^umask 077$')"
arguments_start="$(line_of '^args=\(-o "log-file=')"
launch_start="$(line_of '^ghostscript-printer-app "\$\{args\[@\]\}" server &$')"
arguments_script="$(
  sed -n "1,$((prologue_end - 1))p" "$entrypoint"
  printf 'state_dir=/var/lib/ghostscript-printer-app\n'
  sed -n "${arguments_start},$((launch_start - 1))p" "$entrypoint"
  printf 'printf "%%s\\n" "${args[@]}"\n'
)"

# expect_argument present|absent <argument> NAME=VALUE...
expect_argument() {
  local want="$1" argument="$2"
  shift 2
  local output status found=absent
  set +e
  output="$(env -i PATH="$PATH" "$@" bash -c "$arguments_script" 2>/dev/null </dev/null)"
  status=$?
  set -e
  grep -Fxq -- "$argument" <<< "$output" && found=present
  if [[ "$status" -ne 0 || "$found" != "$want" ]]; then
    printf 'FAIL: %s exited %s with %s %s (expected %s); arguments: %s\n' "$*" "$status" "$argument" "$found" "$want" "$(paste -sd' ' <<< "$output")" >&2
    failures=$((failures + 1))
  else
    printf 'ok: %s -> %s %s\n' "${*:-(unset)}" "$argument" "$want"
  fi
}

expect_argument present listen-hostname=localhost PRINTER_APP_LISTEN_HOSTNAME=localhost
expect_argument absent listen-hostname=localhost
expect_argument absent listen-hostname=localhost PRINTER_APP_LISTEN_HOSTNAME=
# Existing knobs are forwarded as before alongside the listener restriction.
expect_argument present server-port=8000 PORT=8000 PRINTER_APP_LISTEN_HOSTNAME=localhost
expect_argument present server-options=no-web-interface PRINTER_APP_SERVER_OPTIONS=no-web-interface PRINTER_APP_LISTEN_HOSTNAME=localhost

if ((failures > 0)); then
  printf 'FAIL: %d entrypoint validation case(s) did not fail closed\n' "$failures" >&2
  exit 1
fi
printf 'OK: entrypoint rejects malformed web-administration settings and forwards the listener restriction\n'
