#!/usr/bin/env bash
# Keep one Claude Code session per directory running in tmux with Remote
# Control on, resuming the latest conversation in that directory however old.
#
# Usage: claude-rc-sessions.sh [--fresh] [name ...]
#   --fresh   start new conversations instead of resuming
#   name ...  only handle these sessions; default: all in the config
#
# Config: ~/.claude-tools/rc-sessions.conf (see rc-sessions.conf.example),
#         or the file named by $CLAUDE_RC_CONFIG.
#
# Notes:
# - Directories that already have a live Remote Control process are skipped.
# - A directory with no earlier conversation gets a new one.
# - The app shows each session as <name>.<short hostname>.
# - Attach locally with: tmux attach -t rc-<name>
# - Sessions do not survive a reboot; run this again afterwards.

set -u

# `claude remote-control --continue` is not used on purpose: it only finds a
# session within about 4 hours of its server stopping. Plain `claude --continue`
# reads the local transcripts, which have no such limit.

CONFIG="${CLAUDE_RC_CONFIG:-$HOME/.claude-tools/rc-sessions.conf}"
SESSIONS=()
CLAUDE_ARGS=()
START_TIMEOUT=45
host="${HOSTNAME%%.*}"

resume=1
only=()
for arg in "$@"; do
  case "$arg" in
    --fresh) resume=0 ;;
    -h|--help) sed -n '2,/^$/s/^# \{0,1\}//p' "$0"; exit 0 ;;
    -*) echo "Unknown option: $arg (try --help)" >&2; exit 2 ;;
    *) only+=("$arg") ;;
  esac
done

if [ ! -r "$CONFIG" ]; then
  echo "No config at $CONFIG; copy rc-sessions.conf.example there and edit it." >&2
  exit 2
fi
# shellcheck source=/dev/null
. "$CONFIG" || { echo "Could not load $CONFIG" >&2; exit 2; }

for cmd in tmux pgrep claude; do
  command -v "$cmd" >/dev/null || { echo "$cmd not found in PATH" >&2; exit 2; }
done
claude_bin="$(command -v claude)"

for want in ${only[@]+"${only[@]}"}; do
  found=0
  for entry in ${SESSIONS[@]+"${SESSIONS[@]}"}; do
    [ "${entry##*|}" = "$want" ] && found=1
  done
  [ "$found" = 1 ] || { echo "No session named '$want' in $CONFIG" >&2; exit 2; }
done

# When run from inside a Claude session, don't leak that session's variables
# into the new ones.
clean_env=(env)
if [ -n "${CLAUDECODE:-}" ]; then
  while IFS= read -r var; do
    case "$var" in
      CLAUDE_CONFIG_DIR|CLAUDE_CODE_OAUTH_TOKEN) ;;
      CLAUDECODE|CLAUDE_*) clean_env+=(-u "$var") ;;
    esac
  done < <(compgen -e)
fi

# Directories that already have a live `claude remote-control` / `claude rc`,
# or an interactive `claude --remote-control`.
running_dirs() {
  local pid argv0 argv1
  for pid in $(pgrep -x claude; pgrep -f '(^|/)claude (remote-control|rc|--remote-control)( |$)'); do
    [ -r "/proc/$pid/cmdline" ] || continue
    argv0='' argv1=''
    { IFS= read -r -d '' argv0; IFS= read -r -d '' argv1; } 2>/dev/null < "/proc/$pid/cmdline"
    [ "${argv0##*/}" = claude ] || continue
    case "$argv1" in remote-control|rc|--remote-control) ;; *) continue ;; esac
    readlink "/proc/$pid/cwd"
  done | sort -u
}

# tmux does not allow . or : in session names.
tmux_name() { printf 'rc-%s' "${1//[.:]/_}"; }

pane_dead() { [ "$(tmux display-message -p -t "=$1:" '#{pane_dead}' 2>/dev/null)" != 0 ]; }

# launch <name> <dir> <resume: 0|1>
launch() {
  local session cmd
  session="$(tmux_name "$1")"
  # --remote-control has to stay the first argument: running_dirs looks there.
  cmd=("${clean_env[@]}" "$claude_bin" --remote-control "$1.$host")
  [ "$3" = 1 ] && cmd+=(--continue)
  cmd+=(${CLAUDE_ARGS[@]+"${CLAUDE_ARGS[@]}"})
  # remain-on-exit keeps the error on screen if claude quits during startup.
  "${clean_env[@]}" tmux new-session -d -s "$session" -x 200 -y 50 -c "$2" \
    "exec $(printf '%q ' "${cmd[@]}")" \; set-option -w remain-on-exit on
}

# wait_ready <name> <dir>: report the outcome; non-zero if not connected
wait_ready() {
  local name="$1" dir="$2" session screen url fell_back=0
  local deadline=$((SECONDS + START_TIMEOUT))
  session="$(tmux_name "$name")"
  while :; do
    # Visible screen only: a resumed transcript may quote any of these messages.
    screen="$(tmux capture-pane -pJ -t "=$session:" 2>/dev/null)"
    if pane_dead "$session"; then
      screen="$(tmux capture-pane -pJ -S - -t "=$session:" 2>/dev/null)"
      if [ "$resume" = 1 ] && [ "$fell_back" = 0 ] &&
         grep -qi 'no conversation found' <<<"$screen"; then
        echo "[$name] no earlier conversation; starting a new one"
        tmux kill-session -t "=$session"
        launch "$name" "$dir" 0 || return 1
        fell_back=1
        deadline=$((SECONDS + START_TIMEOUT))
        continue
      fi
      echo "[$name] FAILED: claude exited during startup:"
      break
    fi
    url="$(grep -E '^ */remote-control is active' <<<"$screen" |
      grep -oE 'https://[^ ]+/session_[A-Za-z0-9]+' | tail -1)"
    if [ -n "$url" ]; then
      tmux set-option -w -t "=$session:" remain-on-exit off
      echo "[$name] Connected: $url (tmux attach -t $session)"
      return 0
    fi
    if grep -q 'Yes, I trust this folder' <<<"$screen"; then
      echo "[$name] NOT TRUSTED: answer the prompt with: tmux attach -t $session"
      return 1
    fi
    if [ "$SECONDS" -ge "$deadline" ]; then
      echo "[$name] NOT CONFIRMED after ${START_TIMEOUT}s (tmux attach -t $session):"
      break
    fi
    sleep 1
  done
  grep -v '^[[:space:]]*$' <<<"$screen" | tail -8 | sed 's/^/    /'
  return 1
}

running="$(running_dirs)"
started=()
status=0

for entry in ${SESSIONS[@]+"${SESSIONS[@]}"}; do
  dir="${entry%|*}"; name="${entry##*|}"
  if [ ${#only[@]} -gt 0 ] && [[ ! " ${only[*]} " == *" $name "* ]]; then
    continue
  fi
  if [ ! -d "$dir" ]; then
    echo "[$name] SKIP: $dir does not exist"
    status=1
    continue
  fi
  if grep -qxF "$(readlink -f "$dir")" <<<"$running"; then
    echo "[$name] already running in $dir"
    continue
  fi
  session="$(tmux_name "$name")"
  if tmux has-session -t "=$session" 2>/dev/null; then
    if ! pane_dead "$session"; then
      echo "[$name] SKIP: tmux session $session exists but isn't running Remote Control"
      status=1
      continue
    fi
    tmux kill-session -t "=$session"
  fi
  if launch "$name" "$dir" "$resume"; then
    echo "[$name] starting in $dir"
    started+=("$name|$dir")
  else
    echo "[$name] FAILED: tmux could not start it"
    status=1
  fi
done

for item in ${started[@]+"${started[@]}"}; do
  wait_ready "${item%%|*}" "${item#*|}" || status=1
done
exit $status
