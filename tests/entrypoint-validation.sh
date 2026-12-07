#!/usr/bin/env bash
# Fail-closed checks for the settings and the state volume of
# files/container-entrypoint.sh. The entrypoint hands both to the shared
# printing-base startup library, so these source that library at the
# fsdk-containers junction ref (tests/source-printing-base.sh) and call the same
# functions the entrypoint calls. Every case must be rejected before any state
# is touched, so this runs on the host without the image; the accepted values
# are exercised against the real image by tests/core-appliance.sh.
set -Eeuo pipefail

source "$(dirname "$0")/source-printing-base.sh"
failures=0

# expect_rejection <exit status> <diagnostic substring> NAME=VALUE...
expect_rejection() {
  local expected_status="$1" expected_message="$2"
  shift 2
  local output status
  set +e
  output="$(env -i PATH="$PATH" LIB="$LIB" "$@" bash -c 'source "$LIB"; printer_app_validate "Ghostscript Printer Application"' 2>&1 </dev/null)"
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
expect_rejection 64 'PORT must be between 1 and 65535' PORT=0
expect_rejection 64 'PORT must be between 1 and 65535' PORT=65536
expect_rejection 64 'PRINTER_APP_INSTANCE must contain at least one letter' PRINTER_APP_INSTANCE=---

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

# Accepted values never reach the point of exiting, so print the arguments the
# library builds for the server, one per line.
# expect_argument present|absent <argument> NAME=VALUE...
expect_argument() {
  local want="$1" argument="$2"
  shift 2
  local output status found=absent
  set +e
  output="$(env -i PATH="$PATH" LIB="$LIB" "$@" bash -c 'source "$LIB"; printer_app_validate "Ghostscript Printer Application"; printf "%s\n" "${printer_app_args[@]}"' 2>/dev/null </dev/null)"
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
expect_argument present server-port=8000 PORT=8000 PRINTER_APP_LISTEN_HOSTNAME=localhost
expect_argument present server-options=no-web-interface PRINTER_APP_SERVER_OPTIONS=no-web-interface PRINTER_APP_LISTEN_HOSTNAME=localhost
# PRINTER_APP_INSTANCE names the instance in the advertised system name.
expect_argument present "system-name='Ghostscript Printer Application (lab-1)'" PRINTER_APP_INSTANCE=lab-1

# A storage folder that is a symlink is refused with 73 before the library
# follows it out of the volume to change permissions elsewhere.
expect_state_refusal() {
  local label="$1" layout="$2" output status
  set +e
  output="$(env -i PATH="$PATH" LIB="$LIB" STATE="$state_root" bash -c "source \"\$LIB\"; $layout" 2>&1 </dev/null)"
  status=$?
  set -e
  if [[ "$status" -ne 73 || "$output" != *'must not be a symlink'* ]]; then
    printf 'FAIL: %s exited %s (expected 73) with: %s\n' "$label" "$status" "$output" >&2
    failures=$((failures + 1))
  else
    printf 'ok: %s -> 73\n' "$label"
  fi
}
prepare='printer_app_prepare_state "$STATE" ghostscript-printer-app "$STATE/pnm2ppa" "$STATE/hplip" "$STATE/hplip/run" "$STATE/foo2zjs" "$STATE/m2300w"'
scratch="$(mktemp -d)"
outside="$scratch/outside"
mkdir "$outside"
for folder in cups spool pnm2ppa hplip foo2zjs m2300w; do
  state_root="$scratch/state-$folder"
  mkdir "$state_root"
  ln -s "$outside" "$state_root/$folder"
  expect_state_refusal "symlinked $folder folder" "$prepare"
done
state_root="$scratch/state-nested"
mkdir -p "$state_root"
ln -s "$outside" "$state_root/hplip"
expect_state_refusal 'symlinked parent of hplip/run' "$prepare"
if [[ -n "$(ls -A "$outside")" ]]; then
  printf 'FAIL: a refused symlinked folder was written through\n' >&2
  failures=$((failures + 1))
fi

rm -rf "$scratch"

if ((failures > 0)); then
  printf 'FAIL: %d entrypoint validation case(s) did not fail closed\n' "$failures" >&2
  exit 1
fi
printf 'OK: entrypoint settings and storage checks fail closed through the shared startup library\n'
