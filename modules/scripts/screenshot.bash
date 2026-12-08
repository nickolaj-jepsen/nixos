#!/usr/bin/env bash
set -euo pipefail

# A region, then Noctalia's annotation editor. Enter there copies the result to the clipboard;
# a file is written only by the editor's own save.
exec noctalia msg screenshot-region --annotate --copy-to-clipboard --no-save-to-file
