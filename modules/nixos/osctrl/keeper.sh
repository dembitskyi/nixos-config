# shellcheck shell=bash
# Helpers of every keeper script.
osctrl_key=
osctrl_since=$(date +%s)
osctrl_text=starting
osctrl_notes=
osctrl_write() {
  printf '%s\n' "$osctrl_since" "$(date +%s)" "$osctrl_text" "$osctrl_notes" >"$RUNTIME_DIRECTORY/state.new"
  mv "$RUNTIME_DIRECTORY/state.new" "$RUNTIME_DIRECTORY/state"
}
# say KEY TEXT: what the link uses now; logged when KEY changes.
say() {
  if [ "$1" != "$osctrl_key" ]; then
    osctrl_key=$1
    osctrl_since=$(date +%s)
    echo "$2"
  fi
  osctrl_text=$2
  osctrl_write
}
# note TEXT: details for `osctrl status LINK`, never logged.
note() {
  osctrl_notes=$1
  osctrl_write
}
# pause SECONDS: until the next look; `osctrl check` ends it early.
pause() {
  sleep "$1" &
  wait "$!" || kill "$!" 2>/dev/null || true
}
trap : USR1
