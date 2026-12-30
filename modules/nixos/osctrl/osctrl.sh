# shellcheck shell=bash
# shellcheck disable=SC2154
# The generated head defines: links, kept, describe, probe.
off_dir=/var/lib/osctrl/off
run_dir=/run/osctrl

if [ -t 1 ]; then
  bold=$'\e[1m' dim=$'\e[2m' green=$'\e[32m' yellow=$'\e[33m' red=$'\e[31m' plain=$'\e[0m'
else
  bold='' dim='' green='' yellow='' red='' plain=''
fi

usage() {
  cat <<HELP
${bold}osctrl${plain}: the links this machine keeps up by itself, and what each uses right now.

A link is something that exists only some of the time (a tunnel, a machine at
home). Each one is looked after in the background: used while it is there,
skipped while it is not. Nothing here needs a command to keep working; these
are for looking, and for the rare time you want to overrule it.

${bold}Usage${plain}
  osctrl                    The same as 'osctrl status'.
  osctrl status             One line per link: state, what it uses now, for how long.
  osctrl status LINK        Everything about one link, with its last log lines.
  osctrl check [LINK...]    Look now instead of waiting for the next round, then show the result.
  osctrl off LINK...        Stop looking after a link. Stays off across restarts.
  osctrl on LINK...         Look after it again.
  osctrl log [LINK] [ARGS]  Its log; ARGS go to journalctl (-f to follow, -n 50, --since today).
  osctrl help               This text.

${bold}States${plain}
  ${green}on${plain}       Looked after. The NOW column says what it found.
  ${yellow}off${plain}      Turned off with 'osctrl off'.
  ${red}stopped${plain}  Not running though it should be; see 'osctrl status LINK'.
  -        Only measured when you ask, nothing runs in the background.

${bold}Links here${plain}
HELP
  for link in "${links[@]}"; do
    printf '  %-14s %s\n' "$link" "$(describe "$link")"
  done
  cat <<HELP

${bold}Examples${plain}
  osctrl check              Just got home: do not wait for the next round.
  osctrl log -f             Watch every link change state.
  $(printf '%-25s' "osctrl off $example") Leave this one alone until 'osctrl on $example'.

The log has one line per change, not one per look.
HELP
}

die() {
  echo "osctrl: $1" >&2
  exit 2
}

is_link() {
  local link
  for link in "${links[@]}"; do
    [ "$link" = "$1" ] && return 0
  done
  return 1
}

is_kept() {
  local link
  for link in "${kept[@]}"; do
    [ "$link" = "$1" ] && return 0
  done
  return 1
}

need_links() {
  local link
  for link in "$@"; do
    is_link "$link" || die "no link '$link'. Links: ${links[*]}"
  done
}

age() {
  local s=$1
  if [ "$s" -lt 60 ]; then
    echo "${s}s"
  elif [ "$s" -lt 3600 ]; then
    echo "$((s / 60))m"
  elif [ "$s" -lt 86400 ]; then
    echo "$((s / 3600))h $((s % 3600 / 60))m"
  else
    echo "$((s / 86400))d $((s % 86400 / 3600))h"
  fi
}

# Sets state, text, since, looked, notes.
load() {
  state=- text='' since='' looked='' notes=''
  if ! is_kept "$1"; then
    return
  fi
  if [ -e "$off_dir/$1" ]; then
    state=off text="turned off; 'osctrl on $1' resumes it"
    return
  fi
  case $(systemctl is-active "osctrl-$1.service" 2>/dev/null) in
  active) state=on ;;
  *)
    state=stopped text="not running; 'osctrl status $1' shows its log"
    return
    ;;
  esac
  if [ -r "$run_dir/$1/state" ]; then
    {
      read -r since
      read -r looked
      read -r text
      notes=$(cat)
    } <"$run_dir/$1/state"
  else
    text=starting
  fi
}

paint() {
  case $1 in
  on) printf '%s' "$green" ;;
  off) printf '%s' "$yellow" ;;
  stopped) printf '%s' "$red" ;;
  esac
}

table() {
  local now link for
  now=$(date +%s)
  printf '%s%-14s %-8s %-9s %s%s\n' "$bold" LINK STATE FOR NOW "$plain"
  for link in "$@"; do
    load "$link"
    for=''
    if [ -n "$since" ]; then
      for=$(age $((now - since)))
    fi
    if [ "$state" = - ]; then
      text=$(probe "$link" | head -n 1)
    fi
    printf '%-14s %s%-8s%s %-9s %s\n' "$link" "$(paint "$state")" "$state" "$plain" "$for" "$text"
  done
}

detail() {
  local now link=$1 found
  now=$(date +%s)
  load "$link"
  echo "${bold}$link${plain}: $(describe "$link")"
  echo "  state    $(paint "$state")$state$plain${since:+, for $(age $((now - since)))}"
  if [ -n "$text" ]; then
    echo "  now      $text"
  fi
  if [ -n "$looked" ]; then
    echo "  looked   $(age $((now - looked))) ago ('osctrl check $link' looks now)"
  fi
  if [ -n "$notes" ]; then
    echo "  detail   ${notes//$'\n'/$'\n'           }"
  fi
  found=$(probe "$link")
  if [ -n "$found" ]; then
    echo "  measured ${found//$'\n'/$'\n'           }"
  fi
  if is_kept "$link"; then
    echo "  unit     osctrl-$link.service"
    echo "  ${dim}last log lines ('osctrl log $link -f' follows):${plain}"
    journalctl --no-pager -o short -n 8 -u "osctrl-$link.service" 2>/dev/null | sed 's/^/    /' ||
      echo "    (the journal is not readable for you; try: sudo journalctl -u osctrl-$link.service)"
  fi
}

check() {
  local link before waited
  for link in "$@"; do
    is_kept "$link" || continue
    load "$link"
    if [ "$state" != on ]; then
      continue
    fi
    before=$looked
    systemctl kill --kill-whom=main --signal=USR1 "osctrl-$link.service" || continue
    waited=0
    while [ "$waited" -lt 50 ]; do
      load "$link"
      if [ "$looked" != "$before" ]; then
        break
      fi
      sleep 0.2
      waited=$((waited + 1))
    done
  done
  table "$@"
}

example=${kept[0]:-LINK}
command=${1:-status}
if [ $# -gt 0 ]; then
  shift
fi

case $command in
status)
  need_links "$@"
  if [ $# -eq 1 ]; then
    detail "$1"
  elif [ $# -eq 0 ]; then
    table "${links[@]}"
  else
    table "$@"
  fi
  ;;
check)
  need_links "$@"
  if [ $# -eq 0 ]; then
    check "${links[@]}"
  else
    check "$@"
  fi
  ;;
on | off)
  [ $# -gt 0 ] || die "which link? Links: ${kept[*]}"
  need_links "$@"
  for link in "$@"; do
    is_kept "$link" || die "'$link' is only measured on request; there is nothing to turn $command"
    if [ "$command" = off ]; then
      touch "$off_dir/$link"
      systemctl stop "osctrl-$link.service"
      echo "$link is off, and stays off until 'osctrl on $link'."
    else
      rm -f "$off_dir/$link"
      systemctl start "osctrl-$link.service"
      echo "$link is looked after again."
    fi
  done
  ;;
log)
  units=()
  if [ $# -gt 0 ] && is_link "$1"; then
    units=(-u "osctrl-$1.service")
    shift
  else
    for link in "${kept[@]}"; do
      units+=(-u "osctrl-$link.service")
    done
  fi
  [ ${#units[@]} -gt 0 ] || die "no link here writes a log"
  if [ $# -eq 0 ]; then
    set -- -n 40
  fi
  exec journalctl --no-pager -o short "${units[@]}" "$@"
  ;;
help | -h | --help)
  usage
  ;;
*)
  echo "osctrl: no command '$command'" >&2
  echo >&2
  usage >&2
  exit 2
  ;;
esac
