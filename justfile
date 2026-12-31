# `[script]` recipes run under this interpreter; one-liners stay shell recipes.
set script-interpreter := ["bash", "-eu", "-o", "pipefail"]
# Every recipe prints its own error; `[exit-message]` opts a long command back in.
set no-exit-message

nixcmd := "nix --experimental-features 'nix-command flakes'"

[doc('Secrets by name: `just secret` lists them, `just --list secret` the verbs (show, edit, set, rotate, rekey, check, enrol)')]
[group('secret')]
mod secret 'modules/base/secrets/secret.just'

[default]
[doc('List the recipes')]
list:
    just --list

# This machine's host: its short hostname, unless a host card lists that under `aliases`.
[private]
[script]
_this-host:
    read -r _ this _ <<<"$(just _meta)"
    echo "$this"

# A host's routing facts from the flake, space separated: host, this machine's host, class, needs-root,
# activation attrpath, config attrpath, rebuild tool. No hostname means this machine.
# One `nix eval` for all of it: each copies a dirty tree into the store first (~0.4s), so recipes call this once.
# The tool goes last: it may contain spaces (`nix run .#home-manager --`), so a final `read` var takes the rest.
[private]
[script]
_meta hostname='':
    h=$(hostname -s)
    if ! [[ "$h" =~ ^[a-zA-Z0-9._-]+$ && '{{ hostname }}' =~ ^[a-zA-Z0-9._-]*$ ]]; then
        echo "Not a host name: '{{ hostname }}'" >&2
        exit 1
    fi
    meta=$({{ nixcmd }} eval --raw .#justHosts --apply 'j: let
        this = j.aliases."'"$h"'" or "'"$h"'";
        name = if "{{ hostname }}" == "" then this else "{{ hostname }}";
        h = j.hosts.${name} or null;
      in if h == null then "" else "${name} ${this} ${h.class} ${if h.root then "1" else "0"} ${h.activation} ${h.config} ${h.tool}"')
    if [ -z "$meta" ]; then
        echo "No host '{{ if hostname == "" { "$h" } else { hostname } }}' in hosts/ (no host.nix card)." >&2
        exit 1
    fi
    echo "$meta"

# NixOS-only verbs: say so instead of failing on a missing flake attribute. Prints the host's meta line.
[private]
[script]
_require-nixos hostname verb:
    meta=$(just _meta '{{ hostname }}')
    read -r name _ class _ <<<"$meta"
    if [ "$class" != nixos ]; then
        echo "$name is a $class-class host: '{{ verb }}' is nixos-only — use 'just switch'." >&2
        exit 1
    fi
    echo "$meta"

[doc('Build a host (this machine by default), whatever its class')]
[exit-message]
[group('host')]
[script]
build hostname='' *ARGS="":
    meta=$(just _meta '{{ hostname }}')
    read -r _ _ _ _ activation _ <<<"$meta"
    if ! command -v nom >/dev/null; then
        exec {{ nixcmd }} build ".#$activation" {{ ARGS }}
    fi
    { {{ nixcmd }} build ".#$activation" --log-format internal-json -v {{ ARGS }} 2>&1 1>&3 \
        | nom --json; } 3>&1

[doc('Print one config value of a host as JSON without building it; an hm. prefix reads its home-manager config')]
[group('host')]
[script]
eval attr hostname='' *ARGS="":
    attr='{{ attr }}'
    valid='^[a-zA-Z0-9._/+"-]+$'
    if ! [[ "$attr" =~ $valid ]]; then
        echo "Not an attribute path: $attr" >&2
        exit 1
    fi
    meta=$(just _meta '{{ hostname }}')
    read -r _ _ _ _ _ root _ <<<"$meta"
    if [[ "$attr" == hm.* ]]; then
        # A standalone home config is the HM config itself; the others embed it per user.
        apply="c: (if c ? home-manager then c.home-manager.users.\${c.fireproof.username} else c).${attr#hm.}"
    else
        apply="c: c.$attr"
    fi
    {{ nixcmd }} eval --json ".#$root" --apply "$apply" {{ ARGS }}

[arg('target', pattern='[a-zA-Z0-9._@:+-]*')]
[doc('Build + activate a host (this machine by default); a nixos host can also be pushed to target=user@host')]
[group('host')]
[script]
switch hostname='' target='' *ARGS="":
    meta=$(just _meta '{{ hostname }}')
    read -r name this class root _ _ tool <<<"$meta"
    if [ -n '{{ target }}' ]; then
        if [ "$class" != nixos ]; then
            echo "Only a nixos host switches remotely: run 'just switch $name' on {{ target }} itself." >&2
            exit 1
        fi
        nixos-rebuild switch --flake ".#$name" --use-substitutes --target-host '{{ target }}' --sudo {{ ARGS }}
        just fleet '{{ target }}' || true
        exit 0
    fi
    if [ "$name" != "$this" ]; then
        echo "'just switch $name' would apply $name to this machine ($this). To deploy it: just switch $name <ssh target>." >&2
        exit 1
    fi
    if [ "$root" = 1 ]; then sudo="sudo"; else sudo=""; fi
    $sudo $tool switch --flake ".#$name" {{ ARGS }}
    if [ "$class" = nixos ]; then just _failed-units; fi
    if [ "$class" = darwin ]; then just _failed-launchd; fi

[doc('Build + activate a host at next boot (nixos hosts only)')]
[group('host')]
[script]
boot hostname='' *ARGS="":
    meta=$(just _require-nixos '{{ hostname }}' boot)
    read -r name _ <<<"$meta"
    sudo nixos-rebuild boot --flake ".#$name" {{ ARGS }}

[doc('Build + activate a host until reboot (nixos hosts only)')]
[group('host')]
[script]
test hostname='' *ARGS="":
    meta=$(just _require-nixos '{{ hostname }}' test)
    read -r name _ <<<"$meta"
    sudo nixos-rebuild test --flake ".#$name" {{ ARGS }}
    just _failed-units

# The home-manager half only, so this is the fast loop for app configs: zeditor, claude, pi, ...
# [no-cd]: the program starts in the directory you ran just from, not the repo.
[arg('app', pattern='[a-zA-Z0-9._+-]+')]
[doc("Run one program with this host's home-manager config applied, sandboxed in a throwaway $HOME (no switch)")]
[group('host')]
[no-cd]
[positional-arguments]
[script]
try app *ARGS:
    drv=$(just --justfile '{{ justfile() }}' eval 'hm.home.activationPackage.drvPath' | tr -d '"')
    gen=$(nix-build --no-out-link "$drv")
    # "$@" rather than ARGS, which would split a quoted prompt into words.
    exec '{{ justfile_directory() }}/scripts/try.sh' "$gen" "$@"

# Surface launchd jobs owned by nix-darwin or home-manager that exited non-zero.
[private]
[script]
_failed-launchd:
    for scope in user system; do
        if [ "$scope" = system ]; then
            out=$(sudo -n launchctl list 2>/dev/null || true)
            target=system
        else
            out=$(launchctl list 2>/dev/null || true)
            target="gui/$(id -u)"
        fi
        failed=$(awk 'NR > 1 && $2 ~ /^[1-9][0-9]*$/ && ($3 ~ /^org\.nixos\./ || $3 ~ /^org\.nix-community\.home\./) { print $3 " (exit " $2 ")" }' <<<"$out")
        if [ -n "$failed" ]; then
            echo "⚠ failed launchd jobs ($scope):"
            echo "$failed" | sed 's/^/  /'
            echo "  inspect: launchctl print $target/<label>  (logs in ~/Library/Logs)"
        fi
    done

# Activation can succeed while units fail; surface them instead of leaving them to be found later.
[private]
[script]
_failed-units:
    for scope in --system --user; do
        failed=$(systemctl "$scope" --failed --no-legend --plain | awk '{print $1}')
        if [ -n "$failed" ]; then
            echo "⚠ failed units ($scope):"
            echo "$failed" | sed 's/^/  /'
            echo "  inspect: journalctl ${scope/--system/} -b -u <unit>"
        fi
    done

[doc('Diff a host build against the running system (nvd)')]
[group('host')]
[script]
diff hostname='': (build hostname)
    meta=$(just _meta '{{ hostname }}')
    read -r name this class _ <<<"$meta"
    if [ "$name" != "$this" ]; then
        echo "'just diff $name' compares against this machine ($this); run it on $name instead." >&2
        exit 1
    fi
    current=/run/current-system
    if [ "$class" = home ]; then
        current="${XDG_STATE_HOME:-$HOME/.local/state}/nix/profiles/home-manager"
        if [ ! -e "$current" ]; then
            echo "No home-manager generation for $USER yet: run 'just switch' first." >&2
            exit 1
        fi
    fi
    nvd diff "$current" result

[doc('Run nix-tree on a host (this machine by default)')]
[group('host')]
[script]
tree hostname='' *ARGS="":
    meta=$(just _meta '{{ hostname }}')
    read -r _ _ _ _ activation _ <<<"$meta"
    nix-tree --derivation ".#$activation" {{ ARGS }}

[arg('package', pattern='[a-zA-Z0-9._+-]+')]
[doc('Show why a package is in a host closure (this machine by default)')]
[group('host')]
[script]
why-depends package hostname='':
    meta=$(just _meta '{{ hostname }}')
    read -r name _ class _ activation _ <<<"$meta"
    case "$class" in
        nixos) pkgs_attr="nixosConfigurations.$name.pkgs" ;;
        darwin) pkgs_attr="darwinConfigurations.$name.pkgs" ;;
        home) pkgs_attr="homeConfigurations.$name.pkgs" ;;
        *) echo "Unknown host class '$class'." >&2; exit 1 ;;
    esac
    {{ nixcmd }} why-depends --all ".#$activation" ".#$pkgs_attr.{{ package }}"

[arg('class', pattern='nixos|darwin|home')]
[arg('hostname', pattern='[a-zA-Z0-9._-]+')]
[arg('username', pattern='[a-z_][a-z0-9_-]*')]
[doc('Create the host card for a new host; deploy-remote or `secret enrol` gives it keys')]
[group('install')]
new-host hostname username class='nixos':
    scripts/new-host.sh {{ hostname }} {{ username }} {{ class }}

[arg('hostname', pattern='[a-zA-Z0-9._-]+')]
[arg('target', pattern='[a-zA-Z0-9._@:+-]+')]
[confirm("Deploy " + hostname + " to " + target + "? This will FORMAT disks on the target.")]
[doc('Install a host over ssh with nixos-anywhere (formats the target disks)')]
[group('install')]
deploy-remote hostname target:
    scripts/deploy-remote.sh {{ hostname }} {{ target }}

[arg('hostname', pattern='[a-zA-Z0-9._-]+')]
[confirm("Provision " + hostname + " onto the adb-attached phone? It gets new keys, and --replace destroys the guest's disk.")]
[doc("Install a pocketnix host onto the adb-attached phone with new keys (YubiKey); args go to pocketnix's provision (--replace, --help)")]
[group('install')]
provision hostname *ARGS="":
    scripts/provision.sh {{ hostname }} {{ ARGS }}

[arg('target', pattern='[a-zA-Z0-9._@:+-]*')]
[doc('Write hosts/<host>/facter.json from nixos-facter, run here or over ssh on a running target (never reinstalls)')]
[group('install')]
factor hostname=`just _this-host` target='':
    scripts/factor.sh {{ hostname }} '{{ target }}'

[doc('Build the recovery/installer ISO image')]
[exit-message]
[group('install')]
[script]
iso *ARGS="":
    if ! command -v nom >/dev/null; then
        exec {{ nixcmd }} build .#nixosConfigurations.bootstrap.config.system.build.isoImage {{ ARGS }}
    fi
    { {{ nixcmd }} build .#nixosConfigurations.bootstrap.config.system.build.isoImage --log-format internal-json -v {{ ARGS }} 2>&1 1>&3 \
        | nom --json; } 3>&1

[arg('device', pattern='[a-zA-Z0-9/_.:-]*')]
[doc('Build the recovery/installer ISO and flash it to a removable USB disk (lists drives if omitted)')]
[group('install')]
flash-iso device='':
    scripts/flash-iso.sh '{{ device }}'

[doc('Build the recovery/installer ISO and boot it in QEMU/OVMF for testing (--headless for serial console)')]
[group('install')]
iso-vm *ARGS="":
    scripts/iso-vm.sh {{ ARGS }}

[arg('input', pattern='[a-zA-Z0-9._-]*')]
[doc('Update flake.lock')]
[exit-message]
[group('maintenance')]
update input='':
    {{ nixcmd }} flake update {{ input }}

[doc("Bump the hand-pinned packages in pkgs/ (all, or the named ones)")]
[group('maintenance')]
update-packages *names:
    python3 .github/scripts/update_packages.py {{ prepend("--only ", names) }}

[arg('verb', pattern='diff|push')]
[doc("Diff the homelab's alert rules against Grafana Cloud; `push` makes Grafana match, deleting rules only it has")]
[group('maintenance')]
[script]
alerts verb='diff':
    # Its URL and token are the Grafana MCP server's, a home-manager secret.
    secret=$(just eval hm.age.secrets.grafana-homelab-env.path | tr -d '"')
    set -a
    # shellcheck source=/dev/null
    . "$secret"
    set +a
    {{ nixcmd }} run .#grafana-alerts -- {{ verb }}

[arg('verb', pattern='diff|pull|push')]
[doc("Diff the homelab's Grafana dashboards against the repo; `pull` saves Grafana's here, `push` the other way. Deletes none")]
[group('maintenance')]
[script]
dashboards verb='diff':
    # The same secret as `alerts`.
    secret=$(just eval hm.age.secrets.grafana-homelab-env.path | tr -d '"')
    set -a
    # shellcheck source=/dev/null
    . "$secret"
    set +a
    {{ nixcmd }} run .#grafana-dashboards -- {{ verb }} '{{ justfile_directory() }}/modules/homelab/dashboards'

[doc('Format all files using treefmt')]
[group('maintenance')]
fmt:
    {{ nixcmd }} fmt

[doc('Lint and type-check the Python with ruff and ty, in the dev shell')]
[group('maintenance')]
lint:
    {{ nixcmd }} develop --command sh -c 'ruff check . && ty check'

[doc('Check the secrets, then run flake check to validate configuration')]
[exit-message]
[group('maintenance')]
check:
    just secret check
    {{ nixcmd }} flake check

[arg('days', pattern='[0-9]+')]
[confirm("Delete generations and store paths older than " + days + " days?")]
[doc('Collect garbage and delete old generations')]
[group('maintenance')]
[script]
gc days='7':
    if [ "$(uname -s)" = Darwin ]; then
        nix_env=/nix/var/nix/profiles/default/bin/nix-env
        [ -x "$nix_env" ] || nix_env=nix-env
        sudo "$nix_env" -p /nix/var/nix/profiles/system --delete-generations {{ days }}d
        if command -v nh >/dev/null; then
            nh clean user --keep-since {{ days }}d --no-gc --no-direnv
        fi
        sudo nix-collect-garbage --delete-older-than {{ days }}d
    else
        sudo nix-collect-garbage --delete-older-than {{ days }}d
        sudo nix-store --optimise
    fi

[doc('Remove build results and temporary files')]
[group('maintenance')]
clean:
    rm -rf result result-*

[doc('How this machine differs from the repo: settings, login items, apps, edited app configs, pending switch or reboot; changes nothing')]
[group('maintenance')]
[script]
drift:
    meta=$(just _meta)
    read -r _ _ _ _ _ root _ <<<"$meta"
    manifest=$(mktemp)
    trap 'rm -f "$manifest"' EXIT
    {{ nixcmd }} eval --json ".#$root.fireproof.drift.manifest" >"$manifest"
    {{ nixcmd }} run .#drift -- "$manifest"

[arg('hosts', pattern='[a-zA-Z0-9._@: +-]*')]
[doc('What this machine and others (ssh names) run: nixpkgs date, last switch, pending reboot, failed units')]
[group('maintenance')]
[script]
fleet *hosts='homelab minilab':
    # Sent to the others as text, so it must not use anything from this recipe.
    probe() {
        [ -e /etc/NIXOS ] || { echo "$(uname -n): not NixOS"; return; }
        . /etc/os-release
        switched=$(stat -c %y /nix/var/nix/profiles/system)
        reboot=""
        # The same parts as `just drift`.
        for part in kernel kernel-modules; do
            booted=/run/booted-system/$part current=/run/current-system/$part
            # WSL has neither.
            if [ -e "$booted" ] && [ -e "$current" ] && ! [ "$booted" -ef "$current" ]; then reboot="  reboot pending"; fi
        done
        failed=$({ systemctl --failed --no-legend --plain; systemctl --user --failed --no-legend --plain; } 2>/dev/null | awk '{print $1}' | paste -sd' ' || true)
        printf '%-8s nixpkgs %s  switched %s  failed units: %s%s\n' "$(uname -n)" "${BUILD_ID#*.*.}" "${switched%% *}" "${failed:-none}" "$reboot"
    }
    probe
    for host in {{ hosts }}; do
        # NIX_SSHOPTS as in nixos-rebuild: phone-vm is deployed to a port on localhost.
        { declare -f probe; echo probe; } | timeout 20 ssh ${NIX_SSHOPTS:-} -o BatchMode=yes -o ConnectTimeout=5 "$host" bash -s || echo "$host: not reachable"
    done

[doc('What fills the disk, biggest first, with the command that clears each; deletes nothing')]
[group('maintenance')]
disk:
    disk-report

[doc("Set up what development needs but git ignores: direnv and the pi extensions' node_modules; the plugins' own setup is `just dev-setup` in nickolaj-jepsen/agents")]
[group('dev')]
[parallel]
dev-setup: _dev-setup-direnv _dev-setup-pi

[private]
_dev-setup-direnv:
    if command -v direnv >/dev/null 2>&1; then direnv allow .; fi

# Links the built pi extensions' node_modules into the repo, for editor types and `pi -e`.
[private]
[script]
[working-directory('modules/programs/pi/extensions')]
_dev-setup-pi:
    {{ nixcmd }} build {{ justfile_directory() }}#pi-extensions --out-link result
    ln -sfn result/node_modules node_modules
