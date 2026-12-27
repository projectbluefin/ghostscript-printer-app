#!/usr/bin/env bash
set -euo pipefail

# This appliance starts through the shared printing-base startup library
# (/usr/libexec/printer-app/entrypoint-common.sh) so every safety and bug fix
# made in that one script reaches it. The library validates PORT and the
# web-administration knobs, prepares and secures the state volume and seeds the
# CUPS defaults. The local supervisor below stays because it also stops the
# usage-reporting hook on cleanup. Sourcing the library runs nothing.
source /usr/libexec/printer-app/entrypoint-common.sh

state_dir=/var/lib/ghostscript-printer-app

# Validate before any state is touched. The library refuses a malformed value
# with 64 and a setting this image cannot honour with 78, and builds
# printer_app_args for the server command line.
printer_app_validate 'Ghostscript Printer Application'

# Create and secure the state volume (refusing a symlinked folder or an
# unwritable one with 73), including the intermediate directories used by
# driver payloads, then seed the packaged CUPS defaults.
printer_app_prepare_state "$state_dir" ghostscript-printer-app \
  "$state_dir/pnm2ppa" "$state_dir/hplip" "$state_dir/hplip/run" \
  "$state_dir/foo2zjs" "$state_dir/m2300w"
printer_app_seed_cups "$state_dir"

mkdir -p /run/dbus /run/avahi-daemon /run/ghostscript-printer-app

if [[ ! -e "$state_dir/pnm2ppa/pnm2ppa.conf" ]]; then
  cp /usr/share/ghostscript-printer-app/pnm2ppa.conf "$state_dir/pnm2ppa/pnm2ppa.conf"
fi
if [[ ! -e "$state_dir/hplip/hplip.conf" ]]; then
  cp /usr/share/ghostscript-printer-app/defaults/hplip/hplip.conf "$state_dir/hplip/hplip.conf"
fi
cp -a --update=none /usr/share/ghostscript-printer-app/defaults/foo2zjs/. "$state_dir/foo2zjs/"
cp -a --update=none /usr/share/ghostscript-printer-app/defaults/m2300w/. "$state_dir/m2300w/"

export BACKEND_DIR=/usr/lib/ghostscript-printer-app/backend
export CUPS_SERVERBIN=/usr/lib/ghostscript-printer-app
export CUPS_SERVERROOT="$state_dir/cups"
export FILTER_DIR=/usr/lib/ghostscript-printer-app/filter
export PATH="$FILTER_DIR:$PATH"
export PPDC_DATADIR=/usr/share/ppdc
export PPD_PATHS="${PPD_PATHS:-/usr/share/ppd/:$state_dir/ppd/}"
export SPOOL_DIR="$state_dir/spool"
export STATE_DIR="$state_dir"
export STATE_FILE="$state_dir/ghostscript-printer-app.state"
export TESTPAGE_DIR=/usr/share/ghostscript-printer-app
export TMPDIR=/tmp
export USB_QUIRK_DIR="$state_dir"

children=()
stop_children() {
  local index pid
  declare -F printer_app_stop_countme >/dev/null && printer_app_stop_countme
  for ((index = ${#children[@]} - 1; index >= 0; index--)); do
    pid="${children[index]}"
    kill -TERM "$pid" 2>/dev/null || true
  done
  wait "${children[@]}" 2>/dev/null || true
}
handle_signal() {
  trap - TERM INT EXIT
  stop_children
  exit 143
}
trap handle_signal TERM INT
trap stop_children EXIT

# A container that was killed still has these files when it is started again.
# Avahi refuses to start when any live process, itself included, has the PID in
# its old file, and both files satisfy the readiness checks below too soon.
rm -f /run/dbus/system_bus_socket /run/avahi-daemon/pid

dbus-daemon --system --nofork --nopidfile &
children+=("$!")
for _ in $(seq 1 30); do
  [[ -S /run/dbus/system_bus_socket ]] && break
  sleep 0.1
done
[[ -S /run/dbus/system_bus_socket ]]

avahi-daemon --no-drop-root --no-chroot &
children+=("$!")
for _ in $(seq 1 30); do
  [[ -f /run/avahi-daemon/pid ]] && break
  sleep 0.1
done
[[ -f /run/avahi-daemon/pid ]]

# Avahi writes its PID file before it answers on the system bus, and PAPPL
# registers DNS-SD only once at startup. Wait for an answer, or the printers
# stay unadvertised until the next restart.
avahi_ready=0
for _ in $(seq 1 30); do
  if DBUS_SYSTEM_BUS_ADDRESS=unix:path=/run/dbus/system_bus_socket \
    dbus-send --system --print-reply --dest=org.freedesktop.Avahi / \
      org.freedesktop.Avahi.Server.GetAPIVersion >/dev/null 2>&1; then
    avahi_ready=1
    break
  fi
  sleep 0.1
done
if ((!avahi_ready)); then
  printf 'Avahi did not answer on the system bus; DNS-SD advertisements would be missing\n' >&2
  exit 1
fi

args=(-o "log-file=$state_dir/ghostscript-printer-app.log" "${printer_app_args[@]}")
ghostscript-printer-app "${args[@]}" server &
children+=("$!")
declare -F printer_app_start_countme >/dev/null && printer_app_start_countme "$state_dir" ghostscript-printer-app

if wait -n "${children[@]}"; then
  status=1
else
  status=$?
fi
stop_children
trap - TERM INT EXIT
exit "$status"
