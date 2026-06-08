#!/bin/bash
set -u

SELF="/Users/ant/bin/tmux-session-status.sh"
REFRESH_INTERVAL="${TMUX_SESSION_STATUS_INTERVAL:-1}"
CAPTURE_LINES="${TMUX_SESSION_STATUS_LINES:-12}"
WALL_WIDTH="${TMUX_SESSION_STATUS_WALL_WIDTH:-240}"
WALL_HEIGHT="${TMUX_SESSION_STATUS_WALL_HEIGHT:-80}"
ACTIVE_NESTED_SERVER=""

case "$REFRESH_INTERVAL" in
  ''|*[!0-9]*) REFRESH_INTERVAL=1 ;;
esac

case "$CAPTURE_LINES" in
  ''|*[!0-9]*) CAPTURE_LINES=12 ;;
esac

case "$WALL_WIDTH" in
  ''|*[!0-9]*) WALL_WIDTH=240 ;;
esac

case "$WALL_HEIGHT" in
  ''|*[!0-9]*) WALL_HEIGHT=80 ;;
esac

cleanup_active_wall() {
  if [ -n "${ACTIVE_NESTED_SERVER:-}" ]; then
    TMUX= tmux -L "$ACTIVE_NESTED_SERVER" kill-server >/dev/null 2>&1 || true
    ACTIVE_NESTED_SERVER=""
  fi
}

tmux_outer() {
  tmux -S "$1" "${@:2}"
}

get_outer_socket() {
  tmux display-message -p '#{socket_path}'
}

short_path() {
  local path="$1"
  if [[ "$path" == "$HOME"* ]]; then
    printf '~%s' "${path#"$HOME"}"
  else
    printf '%s' "$path"
  fi
}

truncate_text() {
  local text="$1"
  local max="$2"

  if [ "${#text}" -le "$max" ]; then
    printf '%s' "$text"
  else
    printf '%s...' "${text:0:$((max - 3))}"
  fi
}

session_label() {
  local session="$1"
  local window_index="$2"
  local pane_index="$3"
  local pane_id="$4"
  local active="$5"
  local dead="$6"
  local command="$7"
  local path="$8"
  local current_pane="$9"
  local mark state label

  mark=' '
  [ "$pane_id" = "$current_pane" ] && mark='*'

  state='idle'
  [ "$active" = '1' ] && state='active'
  [ "$dead" = '1' ] && state='dead'

  label="$mark ${session}:${window_index}.${pane_index} ${pane_id} ${state} ${command} $(short_path "$path")"
  truncate_text "$label" 90
}

quote_arg() {
  printf '%q' "$1"
}

pane_command() {
  local outer_socket="$1"
  local pane_id="$2"
  local label="$3"

  printf 'TMUX= TMUX_SESSION_STATUS_INTERVAL=%s TMUX_SESSION_STATUS_LINES=%s /bin/bash %s pane %s %s %s' \
    "$(quote_arg "$REFRESH_INTERVAL")" \
    "$(quote_arg "$CAPTURE_LINES")" \
    "$(quote_arg "$SELF")" \
    "$(quote_arg "$outer_socket")" \
    "$(quote_arg "$pane_id")" \
    "$(quote_arg "$label")"
}

render_source_pane() {
  local outer_socket="$1"
  local pane_id="$2"
  local label="$3"
  local now recent

  now="$(date '+%H:%M:%S')"
  printf '\033]2;%s\007' "$label"
  printf '%s\n' "$label"
  printf 'source=%s  refresh=%ss  %s\n' "$pane_id" "$REFRESH_INTERVAL" "$now"
  printf '%s\n' '----------------------------------------------------------------'

  recent="$(tmux_outer "$outer_socket" capture-pane -p -J -t "$pane_id" -S "-$CAPTURE_LINES" 2>/dev/null || true)"
  recent="$(printf '%s\n' "$recent" | sed -e 's/[[:space:]]*$//' -e '/^$/d' | tail -n "$CAPTURE_LINES")"

  if [ -n "$recent" ]; then
    printf '%s\n' "$recent"
  else
    printf '(no recent visible output)\n'
  fi
}

run_pane_monitor() {
  local outer_socket="${1:-}"
  local pane_id="${2:-}"
  local label="${3:-source pane}"

  if [ -z "$outer_socket" ] || [ -z "$pane_id" ]; then
    printf 'usage: %s pane <outer-socket> <pane-id> [label]\n' "$SELF" >&2
    return 2
  fi

  if [ "${TMUX_SESSION_STATUS_PANE_ONCE:-0}" = '1' ]; then
    render_source_pane "$outer_socket" "$pane_id" "$label"
    return 0
  fi

  while :; do
    printf '\033[H\033[2J'
    render_source_pane "$outer_socket" "$pane_id" "$label"
    sleep "$REFRESH_INTERVAL"
  done
}

source_panes() {
  local outer_socket="$1"
  tmux_outer "$outer_socket" list-panes -a -F '#{session_name}|#{window_index}|#{pane_index}|#{pane_id}|#{pane_active}|#{pane_dead}|#{pane_current_command}|#{pane_current_path}'
}

print_wall_plan() {
  local outer_socket current_pane pane_count
  local line session window_index pane_index pane_id active dead command path label

  outer_socket="$(get_outer_socket)"
  current_pane="$(tmux display-message -p '#{pane_id}')"
  pane_count="$(source_panes "$outer_socket" | wc -l | tr -d ' ')"

  printf 'mode=tmux-wall\n'
  printf 'outer_socket=%s\n' "$outer_socket"
  printf 'pane_count=%s\n' "$pane_count"
  printf 'close_keys=q,Escape,F6\n'

  while IFS='|' read -r session window_index pane_index pane_id active dead command path; do
    label="$(session_label "$session" "$window_index" "$pane_index" "$pane_id" "$active" "$dead" "$command" "$path" "$current_pane")"
    printf 'pane=%s label=%s\n' "$pane_id" "$label"
    printf 'command=%s\n' "$(pane_command "$outer_socket" "$pane_id" "$label")"
  done < <(source_panes "$outer_socket")
}

configure_nested_server() {
  local server="$1"

  TMUX= tmux -L "$server" set -g status on
  TMUX= tmux -L "$server" set -g status-style 'bg=colour234,fg=white'
  TMUX= tmux -L "$server" set -g status-left ' F6/q/Esc close '
  TMUX= tmux -L "$server" set -g status-right '#[fg=colour245]%H:%M:%S '
  TMUX= tmux -L "$server" set -g pane-border-status top
  TMUX= tmux -L "$server" set -g pane-border-format '#[fg=colour252,bg=colour238,bold] #{pane_title} #[default]'
  TMUX= tmux -L "$server" set -g pane-active-border-style 'fg=colour220'
  TMUX= tmux -L "$server" set -g pane-border-style 'fg=colour238'
  TMUX= tmux -L "$server" set -g display-panes-time 800
  TMUX= tmux -L "$server" bind-key -T root q kill-server
  TMUX= tmux -L "$server" bind-key -T root Escape kill-server
  TMUX= tmux -L "$server" bind-key -T root F6 kill-server
  TMUX= tmux -L "$server" bind-key -T root C-c kill-server
}

configure_session_wall_server() {
  local server="$1"

  TMUX= tmux -L "$server" set -g status on
  TMUX= tmux -L "$server" set -g status-style 'bg=colour234,fg=white'
  TMUX= tmux -L "$server" set -g status-left ' F7/q/Esc close | read-only session wall '
  TMUX= tmux -L "$server" set -g status-right '#[fg=colour245]%H:%M:%S '
  TMUX= tmux -L "$server" set -g allow-set-title off
  TMUX= tmux -L "$server" set -g allow-rename off
  TMUX= tmux -L "$server" set -g pane-border-status top
  TMUX= tmux -L "$server" set -g pane-border-format '#[fg=colour252,bg=colour238,bold] #{pane_title} #[default]'
  TMUX= tmux -L "$server" set -g pane-active-border-style 'fg=colour220'
  TMUX= tmux -L "$server" set -g pane-border-style 'fg=colour238'
  TMUX= tmux -L "$server" set -g display-panes-time 800
  TMUX= tmux -L "$server" bind-key -T root q kill-server
  TMUX= tmux -L "$server" bind-key -T root Escape kill-server
  TMUX= tmux -L "$server" bind-key -T root F7 kill-server
  TMUX= tmux -L "$server" bind-key -T root C-c kill-server
}

create_nested_wall() {
  local mode="${1:-attach}"
  local outer_socket current_pane server nested_session nested_pane
  local line session window_index pane_index pane_id active dead command path label pane_cmd
  local pane_count nested_count first
  local panes=()

  outer_socket="$(get_outer_socket)"
  current_pane="$(tmux display-message -p '#{pane_id}')"
  server="tmux-session-wall-$$"
  nested_session="wall"
  ACTIVE_NESTED_SERVER="$server"

  while IFS= read -r line; do
    panes+=("$line")
  done < <(source_panes "$outer_socket")

  pane_count="${#panes[@]}"
  if [ "$pane_count" -eq 0 ]; then
    printf 'No tmux panes found on the outer server.\n' >&2
    return 1
  fi

  trap cleanup_active_wall EXIT INT TERM HUP

  first=1
  for line in "${panes[@]}"; do
    IFS='|' read -r session window_index pane_index pane_id active dead command path <<< "$line"
    label="$(session_label "$session" "$window_index" "$pane_index" "$pane_id" "$active" "$dead" "$command" "$path" "$current_pane")"
    pane_cmd="$(pane_command "$outer_socket" "$pane_id" "$label")"

    if [ "$first" -eq 1 ]; then
      nested_pane="$(TMUX= tmux -L "$server" -f /dev/null new-session -dP -F '#{pane_id}' -x "$WALL_WIDTH" -y "$WALL_HEIGHT" -s "$nested_session" -n monitor "$pane_cmd")"
      configure_nested_server "$server"
      first=0
    else
      nested_pane="$(TMUX= tmux -L "$server" split-window -dP -F '#{pane_id}' -t "$nested_session:monitor" "$pane_cmd")"
    fi

    TMUX= tmux -L "$server" select-pane -t "$nested_pane" -T "$label"
    TMUX= tmux -L "$server" select-layout -t "$nested_session:monitor" tiled >/dev/null 2>&1 || true
  done

  TMUX= tmux -L "$server" select-layout -t "$nested_session:monitor" tiled >/dev/null 2>&1 || true
  nested_count="$(TMUX= tmux -L "$server" list-panes -t "$nested_session:monitor" -F '#{pane_id}' | wc -l | tr -d ' ')"

  if [ "$mode" = 'dry-run' ]; then
    printf 'mode=tmux-wall\n'
    printf 'nested_server=%s\n' "$server"
    printf 'source_pane_count=%s\n' "$pane_count"
    printf 'nested_pane_count=%s\n' "$nested_count"
    printf 'status=ok\n'
    cleanup_active_wall
    trap - EXIT INT TERM HUP
    return 0
  fi

  TMUX= tmux -L "$server" attach-session -t "$nested_session"
  cleanup_active_wall
  trap - EXIT INT TERM HUP
}

source_sessions() {
  local outer_socket="$1"
  tmux_outer "$outer_socket" list-sessions -F '#{session_id}|#{session_name}|#{session_windows}|#{session_attached}|#{t:session_activity}'
}

session_wall_label() {
  local session_id="$1"
  local session_name="$2"
  local windows="$3"
  local attached="$4"
  local activity="$5"
  local current_session="$6"
  local display_name label

  display_name="$(truncate_text "$session_name" 56)"

  if [ "$session_id" = "$current_session" ]; then
    label="[ $display_name * ]"
  else
    label="[ $display_name ]"
  fi
  printf '%s' "$label"
}

session_attach_command() {
  local outer_socket="$1"
  local session_name="$2"

  printf 'TMUX= tmux -S %s attach-session -r -t %s' \
    "$(quote_arg "$outer_socket")" \
    "$(quote_arg "$session_name")"
}

print_session_wall_plan() {
  local outer_socket current_session session_count
  local session_id session_name windows attached activity label

  outer_socket="$(get_outer_socket)"
  current_session="$(tmux display-message -p '#{session_id}')"
  session_count="$(source_sessions "$outer_socket" | wc -l | tr -d ' ')"

  printf 'mode=session-attach-wall\n'
  printf 'outer_socket=%s\n' "$outer_socket"
  printf 'session_count=%s\n' "$session_count"
  printf 'close_keys=q,Escape,F7\n'

  while IFS='|' read -r session_id session_name windows attached activity; do
    label="$(session_wall_label "$session_id" "$session_name" "$windows" "$attached" "$activity" "$current_session")"
    printf 'session=%s id=%s label=%s\n' "$session_name" "$session_id" "$label"
    printf 'command=%s\n' "$(session_attach_command "$outer_socket" "$session_name")"
  done < <(source_sessions "$outer_socket")
}

create_session_attach_wall() {
  local mode="${1:-attach}"
  local outer_socket current_session server nested_session nested_pane
  local line session_id session_name windows attached activity label session_cmd
  local session_count nested_count first
  local sessions=()
  local nested_panes=()
  local nested_labels=()

  outer_socket="$(get_outer_socket)"
  current_session="$(tmux display-message -p '#{session_id}')"
  server="tmux-session-attach-wall-$$"
  nested_session="wall"
  ACTIVE_NESTED_SERVER="$server"

  while IFS= read -r line; do
    sessions+=("$line")
  done < <(source_sessions "$outer_socket")

  session_count="${#sessions[@]}"
  if [ "$session_count" -eq 0 ]; then
    printf 'No tmux sessions found on the outer server.\n' >&2
    return 1
  fi

  trap cleanup_active_wall EXIT INT TERM HUP

  first=1
  for line in "${sessions[@]}"; do
    IFS='|' read -r session_id session_name windows attached activity <<< "$line"
    label="$(session_wall_label "$session_id" "$session_name" "$windows" "$attached" "$activity" "$current_session")"
    session_cmd="$(session_attach_command "$outer_socket" "$session_name")"

    if [ "$first" -eq 1 ]; then
      nested_pane="$(TMUX= tmux -L "$server" -f /dev/null new-session -dP -F '#{pane_id}' -x "$WALL_WIDTH" -y "$WALL_HEIGHT" -s "$nested_session" -n sessions 'sleep 100000')"
      configure_session_wall_server "$server"
      first=0
    else
      nested_pane="$(TMUX= tmux -L "$server" split-window -dP -F '#{pane_id}' -t "$nested_session:sessions" 'sleep 100000')"
    fi

    TMUX= tmux -L "$server" set -pt "$nested_pane" allow-set-title off
    TMUX= tmux -L "$server" set -pt "$nested_pane" allow-rename off
    TMUX= tmux -L "$server" select-pane -t "$nested_pane" -T "$label"
    TMUX= tmux -L "$server" respawn-pane -k -t "$nested_pane" "$session_cmd"
    TMUX= tmux -L "$server" select-layout -t "$nested_session:sessions" tiled >/dev/null 2>&1 || true

    nested_panes+=("$nested_pane")
    nested_labels+=("$label")
  done

  TMUX= tmux -L "$server" select-layout -t "$nested_session:sessions" tiled >/dev/null 2>&1 || true
  nested_count="$(TMUX= tmux -L "$server" list-panes -t "$nested_session:sessions" -F '#{pane_id}' | wc -l | tr -d ' ')"

  if [ "$mode" = 'dry-run' ]; then
    local title_check title_errors title i
    title_check='ok'
    title_errors=''
    sleep 1
    for i in "${!nested_panes[@]}"; do
      title="$(TMUX= tmux -L "$server" display-message -p -t "${nested_panes[$i]}" '#{pane_title}' 2>/dev/null || true)"
      if [ "$title" != "${nested_labels[$i]}" ]; then
        title_check='bad'
        title_errors="${title_errors}${nested_panes[$i]} expected=${nested_labels[$i]} actual=${title}; "
      fi
    done

    printf 'mode=session-attach-wall\n'
    printf 'nested_server=%s\n' "$server"
    printf 'source_session_count=%s\n' "$session_count"
    printf 'nested_pane_count=%s\n' "$nested_count"
    printf 'label_titles=%s\n' "$title_check"
    if [ -n "$title_errors" ]; then
      printf 'label_title_errors=%s\n' "$title_errors"
    fi
    printf 'status=ok\n'
    cleanup_active_wall
    trap - EXIT INT TERM HUP
    return 0
  fi

  TMUX= tmux -L "$server" attach-session -t "$nested_session"
  cleanup_active_wall
  trap - EXIT INT TERM HUP
}

usage() {
  cat <<EOF
Usage: $SELF [session-wall|session-wall-plan|session-wall-dry-run|wall|wall-plan|wall-dry-run|pane]

Commands:
  session-wall          Open the read-only per-session attach wall.
  session-wall-plan     Print the sessions and attach commands used to build it.
  session-wall-dry-run  Build the session wall detached, verify it, then exit.
  wall                  Legacy per-pane capture wall.
  wall-plan             Legacy per-pane capture wall plan.
  wall-dry-run          Legacy per-pane capture wall detached verification.
  pane                  Legacy single pane monitor: pane <outer-socket> <pane-id> [label].
EOF
}

command="${1:-session-wall}"
case "$command" in
  session-wall)
    create_session_attach_wall attach
    ;;
  session-wall-plan)
    print_session_wall_plan
    ;;
  session-wall-dry-run)
    create_session_attach_wall dry-run
    ;;
  wall)
    create_nested_wall attach
    ;;
  wall-plan)
    print_wall_plan
    ;;
  wall-dry-run)
    create_nested_wall dry-run
    ;;
  pane)
    shift
    run_pane_monitor "$@"
    ;;
  once)
    print_session_wall_plan
    ;;
  -h|--help|help)
    usage
    ;;
  *)
    usage >&2
    exit 2
    ;;
esac
