#!/usr/bin/env bash
set -euo pipefail

# Feedback through the notification daemon; harmless when none is running.
toast() {
  local icon=dialog-information
  [ "$1" = error ] && icon=dialog-error
  notify-send --app-name="$(basename "$0")" --icon="$icon" "$2" || true
}

AREA=$(slurp -d) || {
  toast error "Screenshot cancelled"
  exit 1
}

if grim -t ppm -g "$AREA" - | satty -f - --initial-tool=arrow --early-exit --copy-command="wl-copy" --action-on-enter="save-to-clipboard" --disable-notifications; then
  toast info "Screenshot copied to clipboard"
else
  toast error "Screenshot failed"
  exit 1
fi
