# Hides a scratchpad when focus leaves it for a window beneath it, as a click on its dimmed
# backdrop does. umbriel has no setting for this. Hover never takes focus from a shown
# scratchpad. A click on bare wallpaper only clears the focus, which a shell panel taking the
# keyboard does too, so it dismisses nothing.
umbriel subscribe windows | jq --unbuffered -nr '
  # held: the scratchpad that last had the focus and is still on screen.
  foreach (inputs | .data? | arrays) as $windows (
    {held: "", hide: null};
    ($windows | map(select(.active)) | first) as $active
    | (if $active != null and $active.scratchpad != "" then $active.scratchpad else .held end) as $held
    | ($windows | map(select(.scratchpad == $held and .visible))) as $shown
    | if $held == "" or ($shown | length) == 0 then
        {held: "", hide: null}
      # Only the same output: a window on another monitor is not behind the scratchpad.
      # A dialog of the scratchpad app can be a window outside it, so its parent counts too.
      elif $active != null and $active.scratchpad == ""
        and any($shown[]; .output == $active.output)
        and all($shown[]; .id != $active.parent)
      then
        # There is no hide action, only the toggle. Letting go here keeps a second event
        # that arrives before the scratchpad is gone from toggling it back.
        {held: "", hide: $held}
      else
        {held: $held, hide: null}
      end;
    .hide // empty
  )
' | while read -r name; do
  umbriel msg scratchpad-toggle "$name" >/dev/null || true
done
