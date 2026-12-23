# Sunshine runs `create` and `remove` around an app; sunshine-stream.service runs `watch` meanwhile.
# A failed step must not stop the rest, and Sunshine refuses the stream if `create` fails.

# A second launch of Steam or VODKA only raises the window it already has, on whatever monitor.
# Fails while one was left elsewhere, so `watch` retries: a locked session refuses the focus, and
# an app that is starting can take it before the move.
bring_apps() {
  local id ids shown
  ids=$(umbriel windows --json |
    jq -r '.[] | select(.output != "sunshine" and (.app_id | test("^(steam$|steam_app_|vodka-launcher$)"))) | .id') || return
  [[ $ids ]] || return 0
  shown=$(umbriel focused-window --json 2>/dev/null | jq -r 'select(.output == "sunshine").id')
  for id in $ids; do
    umbriel msg window-focus "$id"
    # The move takes the focused window. A window's open dialog gets the focus in its place.
    if umbriel focused-window --json | jq -e --arg id "$id" '.id == $id or .parent == $id' >/dev/null; then
      umbriel msg window-move-to-workspace --index 1 --output sunshine
    fi
  done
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
    # Mod+Q, W and E then bring their workspace here; by default the focus goes to its own monitor.
    umbriel config set workspaces.cross_output_switch '"pull"'
    # New windows and the launcher open on the output with the pointer.
    umbriel msg workspace-switch --index 1 --output sunshine
    systemctl --user --no-block restart sunshine-stream.service
    ;;
  remove)
    # First, as this also runs after a compositor crash, when everything below fails.
    systemctl --user --no-block stop sunshine-stream.service
    umbriel config unset workspaces.cross_output_switch
    umbriel outputs --json | jq -e 'any(.[]; .name == "sunshine")' >/dev/null || exit 0
    # A powered-off output neither takes nor gives up a workspace.
    umbriel msg dpms-on sunshine
    umbriel msg dpms-on "$PRIMARY"
    # Windows still there when the output goes would return to the next stream. Moving their
    # workspaces prevents that and, unlike moving windows, works while locked.
    for index in $(umbriel workspaces --json |
      jq -r 'map(select(.output == "sunshine" and (.occupied or .named)).index) | sort | reverse[]'); do
      umbriel msg workspace-move-to-output "$PRIMARY" --index "$index" --output sunshine
    done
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
