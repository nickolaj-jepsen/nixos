# Applies each writable app config (fireproof.writableConfigs):
#   reset    - overwrite with Nix's version, saving what the app changed first
#   merge    - JSON deep-merge (live * nix), rewritten only when changed
#   defaults - JSON deep-merge (nix * live), seeding missing keys only
# Uses MANIFEST ([{name, path, source, mode, prune, permissions}]) and STATE, set by the Nix wrapper.

keep=50

usage() {
  cat >&2 <<'EOF'
config-reset [NAME...]        apply (all by default)
config-reset diff [NAME...]   what the next reset or merge would undo, without doing it
config-reset log [NAME...]    saved changes, newest first (reset-mode only)
config-reset show NAME [N]    the Nth newest saved change (default 1)
EOF
  exit 2
}

# One "name<TAB>path<TAB>source<TAB>mode<TAB>prune<TAB>permissions" line per selected entry; no names selects all.
entries() {
  local all
  all=$(jq -r '.[] | [.name, .path, .source, .mode, .prune, .permissions] | @tsv' "$MANIFEST")
  if (($# == 0)); then
    printf '%s\n' "$all"
    return
  fi
  local name line found
  for name in "$@"; do
    found=
    while IFS= read -r line; do
      if [[ ${line%%$'\t'*} == "$name" ]]; then
        printf '%s\n' "$line"
        found=1
      fi
    done <<<"$all"
    if [[ -z $found ]]; then
      echo "config-reset: unknown config '$name'; known: $(jq -r 'map(.name) | join(", ")' "$MANIFEST")" >&2
      exit 2
    fi
  done
}

# Sorted keys, so a reordering by the app is not a change. Not JSON (comments): as is.
normalize() {
  jq -S . "$1" 2>/dev/null || cat "$1"
}

# What the app changed: the last baseline against the live file. Exits 1 on a change.
changes() {
  local name=$1 path=$2 source=$3 base="$STATE/$1/baseline"
  [[ -f $base ]] || base=$source
  # A symlink is a previous generation's store file, not something the app wrote.
  [[ -f $path && ! -L $path ]] || return 0
  diff -u --label "$name (nix)" --label "$name (live)" <(normalize "$base") <(normalize "$path")
}

# The JSON a merge leaves in the live file.
merged() {
  local path=$1 source=$2 mode=$3 prune=$4 old expr
  if [[ -f $path && ! -L $path ]]; then
    old=$(jq -c . "$path" 2>/dev/null) || old=null
    [[ -n $old ]] || old=null
  else
    old=null
  fi
  if [[ $mode == defaults ]]; then
    expr="((.[0] | if type == \"object\" then $prune else . end) as \$old | .[1] | if type == \"object\" and (\$old | type) == \"object\" then . * \$old else \$old // . end)"
  else
    expr="((.[0] | if type == \"object\" then $prune else . end) as \$old | .[1] | if type == \"object\" and (\$old | type) == \"object\" then \$old * . else . end)"
  fi
  printf '%s\n' "$old" | jq -s "$expr" - "$source"
}

merge_json() {
  local path=$1 source=$2 mode=$3 prune=$4 permissions=$5 tmp
  mkdir -p "$(dirname "$path")"
  tmp=$(mktemp "$path.XXXXXX")
  if ! merged "$path" "$source" "$mode" "$prune" >"$tmp"; then
    rm -f "$tmp"
    return 1
  fi
  chmod "$permissions" "$tmp"
  if [[ -f $path && ! -L $path ]] && cmp -s "$tmp" "$path"; then
    rm -f "$tmp"
  else
    if [[ -L $path ]]; then rm "$path"; fi
    mv "$tmp" "$path"
  fi
}

reset() {
  local name path source mode prune permissions dir stamp
  local list
  list=$(entries "$@")
  while IFS=$'\t' read -r name path source mode prune permissions; do
    [[ -n $name ]] || continue
    if [[ $mode != reset ]]; then
      merge_json "$path" "$source" "$mode" "$prune" "$permissions"
      continue
    fi
    dir="$STATE/$name"
    # The usual case, every switch: the app left the file as the last reset wrote it and Nix's
    # version is the same. Two cmps instead of a diff of two normalized files per config.
    if [[ -f $path && ! -L $path ]] && cmp -s "$source" "$path" && cmp -s "$source" "$dir/baseline"; then
      continue
    fi
    mkdir -p "$dir"
    stamp=$(date +%Y-%m-%dT%H%M%S)
    # Two resets in one second (a switch right after a manual one) keep both.
    while [[ -e $dir/$stamp.diff ]]; do stamp+=_; done
    if ! changes "$name" "$path" "$source" >"$dir/$stamp.diff"; then
      cp "$path" "$dir/$stamp-$(basename "$path")"
      echo "$name: kept the app's changes, see config-reset show $name"
    else
      rm "$dir/$stamp.diff"
    fi

    if [[ -L $path ]] || ! cmp -s "$source" "$path"; then
      if [[ -L $path ]]; then rm "$path"; fi
      mkdir -p "$(dirname "$path")"
      # In place, not a rename: the running app's file watch stays on it and reloads.
      cat "$source" >"$path"
      chmod "$permissions" "$path"
      echo "$name: reset to nix"
    fi
    install -m644 "$source" "$dir/baseline"

    find "$dir" -maxdepth 1 -name '*.diff' -printf '%f\n' | sort -r | tail -n +$((keep + 1)) |
      while IFS= read -r old; do rm -f "$dir/$old" "$dir/${old%.diff}"-*; done
  done <<<"$list"
}

diff_cmd() {
  local name path source mode prune permissions any=
  local list
  list=$(entries "$@")
  while IFS=$'\t' read -r name path source mode prune permissions; do
    if [[ -n $name && ! -e $path ]]; then
      diff -u --label "$name (nix)" --label "$name (live)" <(normalize "$source") /dev/null || any=1
      continue
    fi
    case $mode in
    reset) changes "$name" "$path" "$source" || any=1 ;;
    # `defaults` never overrides the app, so only `merge` can undo something.
    merge)
      [[ -f $path && ! -L $path ]] || continue
      diff -u --label "$name (nix)" --label "$name (live)" \
        <(merged "$path" "$source" "$mode" "$prune" | jq -S .) <(normalize "$path") || any=1
      ;;
    esac
  done <<<"$list"
  [[ -n $any ]] || echo "no changes since the last reset" >&2
}

log_cmd() {
  local name path source mode prune permissions f stamp added removed
  local list
  list=$(entries "$@")
  while IFS=$'\t' read -r name path source mode prune permissions; do
    [[ -n $name && $mode == reset ]] || continue
    [[ -d "$STATE/$name" ]] || continue
    while IFS= read -r f; do
      stamp=${f%.diff}
      added=$(grep -c '^+[^+]' "$STATE/$name/$f" || true)
      removed=$(grep -c '^-[^-]' "$STATE/$name/$f" || true)
      printf '%-24s %s  +%s -%s\n' "$name" "$stamp" "$added" "$removed"
    done < <(find "$STATE/$name" -maxdepth 1 -name '*.diff' -printf '%f\n' | sort -r)
  done <<<"$list"
}

show_cmd() {
  (($# >= 1)) || usage
  entries "$1" >/dev/null
  local n=${2:-1} f
  f=$(find "$STATE/$1" -maxdepth 1 -name '*.diff' -printf '%f\n' 2>/dev/null | sort -r | sed -n "${n}p")
  if [[ -z $f ]]; then
    echo "config-reset: $1 has no saved change #$n" >&2
    exit 1
  fi
  cat "$STATE/$1/$f"
}

case ${1-} in
-h | --help | help) usage ;;
diff) shift && diff_cmd "$@" ;;
log) shift && log_cmd "$@" ;;
show) shift && show_cmd "$@" ;;
*) reset "$@" ;;
esac
