# Sunshine runs `create` and `remove` around an app; sunshine-stream.service runs `watch` meanwhile.
# A failed step must not stop the rest, and Sunshine refuses the stream if `create` fails.

# Moving a window or a workspace changes what the monitors show and takes the focus and pointer.
# Shows the workspaces in $1 again, an earlier `umbriel workspaces --json`, the focused one last.
restore_view() {
  local index window output
  umbriel workspaces --json | jq -r --argjson before "$1" '
    INDEX(.id) as $now
    | $before
    | map(select(.active and $now[.id]) | . + {now: $now[.id]})
    | select(any([.active, .focused, .focused_window] != (.now | [.active, .focused, .focused_window])))
    | sort_by(.focused, (.now.active | not))[]
    | "\(.now.index) \(.focused_window | if . == "" then "-" else . end) \(.now.output)"' |
    while read -r index window output; do
      umbriel msg workspace-switch --index "$index" --output "$output"
      # Scrolls back to the window, and is right even if the indexes shifted since the query.
      [[ $window == - ]] || umbriel msg window-focus "$window"
    done
}

# A second launch of Steam or PengVIn only raises the window it already has, on whatever monitor.
# Fails while one was left elsewhere, so `watch` retries: a locked session refuses the focus, and
# an app that is starting can take it before the move.
bring_apps() {
  local id ids shown view
  ids=$(umbriel windows --json |
    jq -r '.[] | select(.output != "sunshine" and (.app_id | test("^(steam$|steam_app_|pengvin$|pengvin-title$)"))) | .id') || return
  [[ $ids ]] || return 0
  # An open launcher keeps the focus, so each try would only flip the monitors back and forth.
  umbriel layers --json | jq -e 'any(.[]; .mapped and .keyboard_interactivity == "exclusive")' >/dev/null && return 1
  view=$(umbriel workspaces --json)
  shown=$(umbriel focused-window --json 2>/dev/null | jq -r 'select(.output == "sunshine").id')
  for id in $ids; do
    umbriel msg window-focus "$id"
    # The move takes the focused window. A window's open dialog gets the focus in its place.
    if umbriel focused-window --json | jq -e --arg id "$id" '.id == $id or .parent == $id' >/dev/null; then
      umbriel msg window-move-to-workspace --index 1 --output sunshine
    fi
  done
  restore_view "$view"
  # Big Picture can already be open here, and has to keep the focus.
  [[ ! $shown ]] || umbriel msg window-focus "$shown"
  return 1
}

case "$1" in
  create)
    umbriel output-destroy sunshine &>/dev/null
    # Without the output Sunshine shows a physical monitor. It drops our stderr, so log the error.
    systemd-cat -t sunshine-stream umbriel output-create sunshine \
      "${SUNSHINE_CLIENT_WIDTH}x$SUNSHINE_CLIENT_HEIGHT@$SUNSHINE_CLIENT_FPS" || exit 0
    # While the monitors sleep, the switch below leaves the pointer on one of them.
    umbriel msg dpms-on
    # New windows and the launcher open on the output with the pointer.
    umbriel msg workspace-switch --index 1 --output sunshine
    systemctl --user --no-block restart sunshine-stream.service
    ;;
  remove)
    # First, as this also runs after a compositor crash, when everything below fails.
    systemctl --user --no-block stop sunshine-stream.service
    umbriel outputs --json | jq -e 'any(.[]; .name == "sunshine")' >/dev/null || exit 0
    # A powered-off output neither takes nor gives up a workspace.
    umbriel msg dpms-on sunshine
    umbriel msg dpms-on "$PRIMARY"
    view=$(umbriel workspaces --json | jq 'map(select(.output != "sunshine"))')
    # Windows still there when the output goes would return to the next stream. Moving their
    # workspaces prevents that and, unlike moving windows, works while locked. The focused one goes
    # too, even if empty, or the focus lands on the monitor nearest the stream.
    for index in $(umbriel workspaces --json |
      jq -r 'map(select(.output == "sunshine" and (.occupied or .named or .focused)).index) | sort | reverse[]'); do
      umbriel msg workspace-move-to-output "$PRIMARY" --index "$index" --output sunshine
    done
    restore_view "$view"
    umbriel output-destroy sunshine
    ;;
  watch)
    until bring_apps; do sleep 2; done &
    # Sunshine runs no undo command when a client only disconnects, but does when it is restarted.
    # Two minutes leave time to resume. It binds 47998, its video port, only for a connected client.
    idle=0
    while ((idle < 60)); do
      if [[ $(ss -Hlun sport = :47998) ]]; then idle=0; else idle=$((idle + 1)); fi
      sleep 2
    done
    # Not `restart`: starting a stopped Sunshine would pull in graphical-session.target.
    systemctl --user --no-block try-restart sunshine.service
    ;;
esac
exit 0
