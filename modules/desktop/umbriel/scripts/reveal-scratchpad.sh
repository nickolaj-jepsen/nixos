#!@shell@
# The app opens a folder in the window it has, and cannot make Umbriel reveal it.
if [[ -n "${UMBRIEL_SOCKET:-}" && @when@ ]]; then
  id=$(umbriel windows --json 2>/dev/null | @jq@ -r '
    map(select(.app_id == "@appId@" and .scratchpad == "@scratchpad@"))
    | sort_by([.active, .visible, .focused]) | last | .id // empty
  ')
  if [[ -n "$id" ]]; then
    umbriel msg window-focus "$id" >/dev/null 2>&1 || true
  fi
fi
exec @command@ "$@"
