# What is filling the disk, biggest first, each with the command that clears it.
# Read-only: it measures and prints, and never deletes anything itself.
#
# Every check runs in parallel; the nix store scan sets the pace (~45 s).
#
# Sizes are bytes allocated on disk, not apparent size: a sparse VM image counts what it
# uses, not what it declares. On btrfs du cannot see compression, it reports a file stored
# at a third of its size in full, and only root can read what is stored. So where sudo asks
# no password the sizes come from compsize: after compression, data shared between files
# (reflinks) counted once. Elsewhere they are du's: compression not counted, shared data
# shown under each file so entries can overlap and add up to more than is used, and paths
# other users own (/tmp) counted only as far as they are readable. On btrfs, the summary
# under the header comes from `btrfs filesystem usage`, which also counts what no file
# shows: metadata.
#
# Every path belongs to one entry: those that clear something name their paths in
# `claimed`, and the "other" entries take what is left. So the entries add up to what the
# filesystem uses, and the line at the end says how closely.

# A check that fails reports less, it does not stop the others.
set +e

out=$(mktemp -d)
trap 'rm -rf "$out"' EXIT

is_darwin=0
[ "$(uname -s)" = Darwin ] && is_darwin=1

# Bytes in the given paths, 0 when none exist. With one_fs=1 compsize skips what is mounted
# below them, nested subvolumes too.
bytes() {
  local p existing=() size=
  for p in "$@"; do [ -e "$p" ] && existing+=("$p"); done
  [ "${#existing[@]}" -eq 0 ] && { echo 0; return; }
  # "TOTAL  44%  <stored>  <uncompressed>  <referenced>". compsize prints no total for
  # paths holding no regular file, and stops at a mount that is not btrfs: du answers then.
  [ -n "$compsize" ] && size=$(sudo -n "$compsize" ${one_fs:+-x} -b "${existing[@]}" 2>/dev/null |
    sed -n 's/^TOTAL[[:space:]]*[0-9]*%[[:space:]]*\([0-9]*\).*/\1/p')
  [ -n "$size" ] || size=$(du -sc --block-size=1 "${existing[@]}" 2>/dev/null | tail -1 | cut -f1)
  echo "$size"
}

human() { numfmt --to=iec-i --suffix=B --format=%.1f "$1"; }

# The n biggest of the given paths as "name size, name size", named relative to <base>. du
# picks them, since one compsize run per path is too slow for a directory like /tmp; only
# the n it names are measured again, and ordered by that.
# biggest <n> <base> <path>...
biggest() {
  local n=$1 base=${2%/}
  shift 2
  [ "$#" -eq 0 ] && return 0
  printf '%s\0' "$@" | xargs -0r du -s --block-size=1 2>/dev/null | sort -rn | head -n "$n" |
    while IFS=$'\t' read -r _ path; do printf '%s\t%s\n' "$(bytes "$path")" "${path%/}"; done |
    sort -rn |
    while IFS=$'\t' read -r size path; do printf '%s %s, ' "${path#"$base"/}" "$(human "$size")"; done |
    sed 's/, $//'
}

# The n biggest entries of a directory.
top() {
  local dir=$1 n=${2:-3} entries=()
  [ -d "$dir" ] || return 0
  mapfile -d '' entries < <(find "$dir" -mindepth 1 -maxdepth 1 -print0 2>/dev/null)
  biggest "$n" "$dir" "${entries[@]}"
}

data_home=${XDG_DATA_HOME:-$HOME/.local/share}
worktree_root=${WT_WORKTREE_ROOT:-$HOME/worktrees}

# The paths an entry of their own counts. A check that measures a new path adds it here.
claimed=(
  /nix/store /tmp /var/log/journal
  "$HOME" "$HOME/.cache" "$HOME/.local" "$HOME/.config" "$HOME/.mozilla"
  "$HOME"/.cache/{nix,uv,npm,pip,go-build,cargo-build,gradle/caches,gradle/wrapper}
  "$HOME"/{.npm,.pnpm-store,go/pkg/mod,.cargo/registry,.cargo/git}
  "$data_home"/{pnpm/store,Trash,Steam}
  "$HOME"/{.claude,.claude-work}/projects "$HOME"/.pi/{agent,work}/sessions
  "$HOME"/{dev,Development,nixos,models,vms,Downloads} "$worktree_root"
)
if [ "$is_darwin" = 1 ]; then
  claimed+=("$HOME/.Trash" "$HOME/.colima" "$HOME/.lima" "$HOME/Library" "$HOME/Library/Caches" "$HOME/Library/Caches/Homebrew")
fi

# What no entry claims in a directory, NUL-separated: its entries, opening up only those
# with a claimed path inside.
rest() {
  local entry path inside
  while IFS= read -r -d '' entry; do
    inside=
    for path in "${claimed[@]}"; do
      [ "$path" = "$entry" ] && continue 2
      [[ $path == "$entry"/* ]] && inside=1
    done
    if [ -n "$inside" ]; then rest "$entry"; else printf '%s\0' "$entry"; fi
  done < <(find "${1%/}/" -mindepth 1 -maxdepth 1 ! -type l -print0 2>/dev/null)
}

# emit_rest <key> <dir> <label> <command>...: an entry for what is left in a directory.
emit_rest() {
  local key=$1 dir=$2 label=$3 paths=()
  shift 3
  mapfile -d '' paths < <(rest "$dir")
  [ "${#paths[@]}" -eq 0 ] && return 0
  emit "$key" "$(bytes "${paths[@]}")" "$label" "biggest: $(biggest 4 "$dir" "${paths[@]}")" "$@"
}

# emit <key> <bytes> <label> <detail> <command>...: one entry, sorted by bytes.
# A bytes of -1 is a size this cannot measure; it sorts last and prints "?". nested=1 marks
# an entry that is also inside another one, or not on /, and stays out of the sum.
emit() {
  local key=$1 size=$2 label=$3 detail=$4
  shift 4
  [[ $size =~ ^-?[0-9]+$ ]] || return 0
  [ "$size" = 0 ] && return 0
  {
    printf '%s\t%s\n' "$size" "${nested:-0}"
    printf '%s\t%s\n' "$label" "$detail"
    printf '%s\n' "$@"
  } >"$out/$key"
}

check_nix_store() {
  local total dead count
  total=$(bytes /nix/store)
  mapfile -t dead < <(nix-store --gc --print-dead 2>/dev/null)
  count=${#dead[@]}
  local freed=0
  if [ "$count" -gt 0 ]; then
    freed=$(printf '%s\n' "${dead[@]}" | xargs nix path-info --json 2>/dev/null |
      jq -s '[.[] | .[]? | .narSize? // 0] | add // 0')
  fi
  emit nix-store "$total" "nix store" "$count dead paths, up to $(human "$freed") free now (optimise hard links can make it less)" \
    "nix-store --gc                    # dead paths only" \
    "nh clean all --keep-since 3d      # also old generations and result links (sudo)"
}

check_nix_cache() {
  emit nix-cache "$(bytes "$HOME/.cache/nix")" "nix eval/fetch cache" "~/.cache/nix" \
    "rm -rf ~/.cache/nix"
}

check_tmp() {
  local scope="readable part; " nested=0
  [ -n "$compsize" ] && scope=
  [ "$is_darwin" = 0 ] && [ "$(stat -f -c %T /tmp)" = tmpfs ] && nested=1
  local cmds=("rm -rf /tmp/<name>")
  [ "$is_darwin" = 0 ] && cmds=("sudo systemd-tmpfiles --clean     # entries older than 10 days" "${cmds[@]}")
  emit tmp "$(bytes /tmp)" "/tmp" "${scope}biggest: $(top /tmp)" "${cmds[@]}"
}

# Docker's own sizes are before compression and count shared layers more than once, so the
# entry is sized from its directory where that is readable.
check_docker() {
  command -v docker >/dev/null || return 0
  [ -n "$docker_root" ] || return 0
  # Docker prints decimal units ("3.312GB", "189MB (100%)").
  local type size reclaim name cmd total=0 stored=0 nested=0 parts=() cmds=()
  # On macOS Docker's disk lives inside the Colima/Lima VM, counted by check_colima.
  [ "$is_darwin" = 1 ] && nested=1
  while IFS=$'\t' read -r type size reclaim; do
    case $type in
      Images) name=images cmd="docker image prune -a            # every image no container uses" ;;
      Containers) name=containers cmd="docker container prune           # stopped containers" ;;
      "Local Volumes") name=volumes cmd="docker volume prune -a           # unused volumes, named ones too: their data goes" ;;
      "Build Cache") name="build cache" cmd="docker builder prune -a" ;;
      *) continue ;;
    esac
    total=$((total + $(numfmt --from=si "${size%B}")))
    [ "$size" = 0B ] && continue
    parts+=("$name $size (${reclaim%% *} unused)")
    [ "${reclaim%% *}" = 0B ] || cmds+=("$cmd")
  done < <(docker system df --format '{{.Type}}\t{{.Size}}\t{{.Reclaimable}}' 2>/dev/null)
  # Running containers mount overlays in there, which compsize does not read.
  [ -n "$compsize" ] && stored=$(one_fs=1 bytes "$docker_root")
  [ "$stored" -gt 0 ] && total=$stored
  emit docker "$total" "docker" "by its own count, before compression: $(printf '%s, ' "${parts[@]}" | sed 's/, $//')" "${cmds[@]}"
}

check_uv() {
  local dir
  dir=$(uv cache dir 2>/dev/null || echo "$HOME/.cache/uv")
  emit uv "$(bytes "$dir")" "uv cache" "$dir" \
    "uv cache prune                    # entries no longer used" \
    "uv cache clean                    # everything"
}

check_pnpm() {
  emit pnpm "$(bytes "$data_home/pnpm/store" "$HOME/.pnpm-store")" "pnpm store" "content-addressed packages" \
    "pnpm store prune                  # packages no project references"
}

check_npm() {
  emit npm "$(bytes "$HOME/.cache/npm" "$HOME/.npm")" "npm cache" "~/.cache/npm" \
    "npm cache clean --force"
}

check_pip() {
  emit pip "$(bytes "$HOME/.cache/pip")" "pip cache" "~/.cache/pip" \
    "rm -rf ~/.cache/pip"
}

check_go() {
  emit go "$(bytes "$HOME/go/pkg/mod" "$HOME/.cache/go-build")" "go caches" "module cache and build cache" \
    "nix shell nixpkgs#go -c go clean -cache -modcache"
}

check_cargo() {
  emit cargo "$(bytes "$HOME/.cargo/registry" "$HOME/.cargo/git" "$HOME/.cache/cargo-build")" "cargo caches" "registry, git checkouts, build-dir intermediates" \
    "rm -rf ~/.cargo/registry/cache ~/.cargo/git/checkouts ~/.cache/cargo-build"
}

check_gradle() {
  emit gradle "$(bytes "$HOME/.cache/gradle/caches" "$HOME/.cache/gradle/wrapper")" "gradle caches" "dependencies and wrapper distributions" \
    "rm -rf ~/.cache/gradle/caches ~/.cache/gradle/wrapper"
}

check_cache_other() {
  emit_rest cache-other "$HOME/.cache" "other ~/.cache" \
    "rm -rf ~/.cache/<name>            # caches refill themselves"
}

check_local_other() {
  emit_rest local-other "$HOME/.local" "other ~/.local" \
    "dust -d 3 ~/.local                # app data and state: look before deleting"
}

check_app_profiles() {
  emit app-profiles "$(bytes "$HOME/.config" "$HOME/.mozilla")" "app profiles" \
    "~/.config and ~/.mozilla; biggest: $(biggest 4 "$HOME" "$HOME/.mozilla" "$HOME"/.config/*/)" \
    "dust -d 2 ~/.config ~/.mozilla    # settings and logins: clear caches from the app"
}

check_projects() {
  local paths=() p
  for p in "$HOME"/dev/*/ "$HOME"/Development/*/ "$HOME/nixos"; do [ -d "$p" ] && paths+=("$p"); done
  emit projects "$(bytes "$HOME/dev" "$HOME/Development" "$HOME/nixos")" "projects" "~/dev, ~/Development and ~/nixos; biggest: $(biggest 4 "$HOME" "${paths[@]}")" \
    "kondo ~/dev                       # build dirs, pick per project"
}

check_home_other() {
  emit_rest home-other "$HOME" "other ~" \
    "dust -d 2 ~"
}

# /nix/var, /var, /etc, /root and other users' homes.
check_system() {
  emit_rest system / "rest of the system" \
    "sudo dust -x -d 3 /var /root"
}

check_build_dirs() {
  local roots=() r report total projects
  for r in "$HOME/dev" "$HOME/Development" "$HOME/nixos" "$HOME/worktrees"; do [ -d "$r" ] && roots+=("$r"); done
  [ "${#roots[@]}" -eq 0 ] && return 0
  report=$(kondo --dry-run --older 2M "${roots[@]}" 2>/dev/null | tail -1)
  # "Projects cleaned: 0/8, Bytes deleted: 0.0B / 354.9MiB"
  projects=$(sed -n 's|.*Projects cleaned: [0-9]*/\([0-9]*\).*|\1|p' <<<"$report")
  total=$(sed -n 's|.* / \([0-9.]*[KMGT]\?\)i\?B$|\1|p' <<<"$report")
  [ -n "$total" ] || return 0
  nested=1 emit build-dirs "$(numfmt --from=iec "$total")" "build dirs" "${projects:-0} projects idle 2+ months (node_modules, target, .venv...); part of projects and worktrees" \
    "kondo -o 2M ~/dev ~/nixos ~/worktrees   # pick per project" \
    "kondo --dry-run -o 2M ~/dev             # just list them"
}

check_worktrees() {
  local count
  count=$(find "$worktree_root" -mindepth 2 -maxdepth 2 -type d 2>/dev/null | wc -l)
  emit worktrees "$(bytes "$worktree_root")" "worktrees" "$count open; biggest repos: $(top "$worktree_root")" \
    "wt clean                          # pick from those with nothing uncommitted" \
    "wt list                           # then wt close <name>"
}

check_journal() {
  command -v journalctl >/dev/null || return 0
  local size
  size=$(journalctl --disk-usage 2>/dev/null | sed -n 's/.*take up \([0-9.]*[KMGT]\?\).*/\1/p')
  [ -n "$size" ] || return 0
  emit journal "$(numfmt --from=iec "$size")" "systemd journal" "this user's view of it" \
    "sudo journalctl --vacuum-size=200M"
}

check_trash() {
  if [ "$is_darwin" = 1 ]; then
    emit trash "$(bytes "$HOME/.Trash")" "trash" "~/.Trash" \
      "rm -rf ~/.Trash/*"
  else
    emit trash "$(bytes "$data_home/Trash")" "trash" "~/.local/share/Trash" \
      "rm -rf ~/.local/share/Trash/{files,info,expunged}"
  fi
}

check_homebrew() {
  emit homebrew "$(bytes "$HOME/Library/Caches/Homebrew")" "Homebrew cache" "~/Library/Caches/Homebrew" \
    "brew cleanup --prune=all"
}

check_colima() {
  emit colima "$(bytes "$HOME/.colima" "$HOME/.lima")" "Colima/Lima VMs" "~/.colima and ~/.lima" \
    "colima stop && docker system prune -a"
}

check_library_caches() {
  emit_rest library-caches "$HOME/Library/Caches" "other ~/Library/Caches" \
    "dust -d 2 ~/Library/Caches"
}

check_library_other() {
  emit_rest library-other "$HOME/Library" "other ~/Library" \
    "dust -d 2 ~/Library"
}

check_transcripts() {
  emit transcripts "$(bytes "$HOME/.claude/projects" "$HOME/.claude-work/projects" "$HOME/.pi/agent/sessions" "$HOME/.pi/work/sessions")" \
    "agent transcripts" "kept on purpose: auto-gate and /mine read them" \
    "find ~/.claude*/projects ~/.pi/*/sessions -name '*.jsonl' -mtime +180 -delete   # older than 6 months"
}

check_models() {
  emit models "$(bytes "$HOME/models")" "local models" "biggest: $(top "$HOME/models")" \
    "rm ~/models/<file>.gguf"
}

check_vms() {
  emit vms "$(bytes "$HOME/vms")" "VM images" "biggest: $(top "$HOME/vms")" \
    "rm ~/vms/<image>                  # shut the VM down first"
}

check_steam() {
  emit steam "$(bytes "$data_home/Steam")" "Steam" "games and shader caches" \
    "# Steam → Settings → Storage, uninstall what you don't play"
}

check_downloads() {
  emit downloads "$(bytes "$HOME/Downloads")" "Downloads" "biggest: $(top "$HOME/Downloads")" \
    "rm ~/Downloads/<file>"
}

# btrfs counts what du cannot: metadata (stored twice on DUP) is real usage no file shows.
check_btrfs_metadata() {
  [ -n "$btrfs_usage" ] || return 0
  local size used ratio slack cmds=()
  read -r size used < <(sed -n 's/^Metadata,[A-Za-z0-9]*: Size:\([0-9]*\), Used:\([0-9]*\).*/\1 \2/p' <<<"$btrfs_usage" | head -1)
  [ -n "$used" ] || return 0
  ratio=$(sed -n 's/^ *Metadata ratio:[[:space:]]*\([0-9]*\).*/\1/p' <<<"$btrfs_usage")
  ratio=${ratio:-1}
  slack=$(((size - used) * ratio))
  # Only worth a balance when a real amount is reserved but empty.
  [ "$slack" -gt $((2 * 1024 ** 3)) ] &&
    cmds=("sudo btrfs balance start -musage=50 /   # hand emptied metadata chunks back")
  emit btrfs-metadata "$((used * ratio))" "btrfs metadata" \
    "$(human "$used") stored ${ratio}x, $(human "$slack") more reserved but empty; grows with file count and snapshots" \
    "${cmds[@]}"
}

checks=(
  check_nix_store check_nix_cache check_tmp check_docker
  check_uv check_pnpm check_npm check_pip check_go check_cargo check_gradle
  check_cache_other check_local_other check_app_profiles check_projects
  check_home_other check_build_dirs check_worktrees check_trash
  check_transcripts check_models check_vms check_steam check_downloads
)
if [ "$is_darwin" = 1 ]; then
  checks+=(check_homebrew check_colima check_library_caches check_library_other)
else
  # Walking / on APFS double-counts firmlinks and hits SIP; journal/btrfs are Linux-only.
  checks+=(check_system check_journal check_btrfs_metadata)
fi

# The checks inherit this; empty unless / is btrfs.
btrfs_usage=
if [ "$is_darwin" = 0 ] && [ "$(stat -f -c %T /)" = btrfs ] && command -v btrfs >/dev/null; then
  btrfs_usage=$(btrfs filesystem usage -b / 2>/dev/null)
fi

# Set where bytes() can ask compsize: on btrfs, with a sudo that needs no password. By its
# full path, which sudo's secure_path does not hold.
compsize=
if [ -n "$btrfs_usage" ] && sudo -n true 2>/dev/null; then compsize=$(command -v compsize); fi

# Docker's directory is its own entry, or part of the system's when it does not answer.
docker_root=
command -v docker >/dev/null && docker_root=$(timeout 10 docker info -f '{{.DockerRootDir}}' 2>/dev/null)
[ "$is_darwin" = 0 ] && [ -n "$docker_root" ] && claimed+=("$docker_root")

# Other filesystems are not part of /, and /mnt may hold / again by its top-level subvolume.
if [ "$is_darwin" = 0 ]; then
  claimed+=(/mnt)
  root_source=$(findmnt -rno SOURCE / | sed 's/\[.*//')
  while read -r target source; do
    [ "${source%%\[*}" = "$root_source" ] || claimed+=("$target")
  done < <(findmnt -rno TARGET,SOURCE)
fi

echo "measuring ${#checks[@]} places, the nix store takes longest..." >&2
for c in "${checks[@]}"; do "$c" & done
wait

if [ -t 1 ]; then bold=$'\e[1m' dim=$'\e[2m' reset=$'\e[0m'; else bold='' dim='' reset=''; fi

df -h --output=avail,size,pcent / | tail -1 | {
  read -r avail size pcent
  printf '%s%s free of %s on / (%s used)%s\n' "$bold" "$avail" "$size" "$pcent" "$reset"
}

if [ -n "$btrfs_usage" ]; then
  # "Label:   <bytes>" from the Overall block.
  field() { sed -n "s/^ *$1:[[:space:]]*\([0-9]*\).*/\1/p" <<<"$btrfs_usage" | head -1; }
  used=$(field Used) unalloc=$(field "Device unallocated")
  data=$(sed -n 's/^Data,[A-Za-z0-9]*: Size:[0-9]*, Used:\([0-9]*\).*/\1/p' <<<"$btrfs_usage" | head -1)
  if [ -n "$used" ] && [ -n "$data" ] && [ -n "$unalloc" ]; then
    printf '%sbtrfs: %s used = %s data + %s metadata and system; %s unallocated%s\n' \
      "$dim" "$(human "$used")" "$(human "$data")" "$(human $((used - data)))" "$(human "$unalloc")" "$reset"
    # New metadata chunks come out of the unallocated space, so writes can fail before df hits 0.
    [ "$unalloc" -lt $((2 * 1024 ** 3)) ] &&
      printf '%sunallocated is nearly gone: btrfs can refuse writes before df shows full%s\n' "$dim" "$reset"
  fi
  if [ -n "$compsize" ]; then
    printf '%ssizes are what is stored, after compression%s\n' "$dim" "$reset"
  else
    printf '%ssizes are before compression (du): no passwordless sudo to ask compsize%s\n' "$dim" "$reset"
  fi
fi
echo

listed=0
for f in "$out"/*; do
  [ -e "$f" ] || continue
  IFS=$'\t' read -r size nested <"$f"
  [ "$nested" = 0 ] && [ "$size" -gt 0 ] && listed=$((listed + size))
done

for f in "$out"/*; do
  [ -e "$f" ] || continue
  printf '%s\t%s\n' "$(head -1 "$f")" "$f"
done | sort -t$'\t' -k1,1nr | while IFS=$'\t' read -r size _ f; do
  IFS=$'\t' read -r label detail < <(sed -n 2p "$f")
  if [ "$size" = -1 ]; then shown='?'; else shown=$(human "$size"); fi
  printf '%s%8s  %-20s%s %s\n' "$bold" "$shown" "$label" "$reset" "$detail"
  tail -n +3 "$f" | while IFS= read -r cmd; do printf '          %s$ %s%s\n' "$dim" "$cmd" "$reset"; done
done

# Only compsize's sizes compare with what btrfs counts.
if [ -n "$compsize" ] && [ -n "$used" ]; then
  printf '\n%sThese add up to %s; btrfs counts %s used. Data shared between two entries is in both.%s\n' \
    "$dim" "$(human "$listed")" "$(human "$used")" "$reset"
fi
