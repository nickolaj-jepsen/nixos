# `[script]` recipes run under this interpreter; one-liners stay shell recipes.
set script-interpreter := ["bash", "-eu", "-o", "pipefail"]
# Every recipe prints its own error; `[exit-message]` opts a long command back in.
set no-exit-message

nixcmd := "nix --experimental-features 'nix-command flakes'"

# pkgs/age-secrets, run from the flake so it uses the age the lock pins.
secrets := nixcmd + " run .#age-secrets --"

[default]
[doc('List the recipes')]
list:
    just --list

# This machine's host: its short hostname, unless a host card lists that under `aliases`.
[private]
[script]
_this-host:
    h=$(hostname -s)
    {{ nixcmd }} eval --raw .#hostAliases --apply "a: a.\"$h\" or \"$h\""

# A host's routing facts from the flake, space separated: class, needs-root, activation attrpath, rebuild tool.
# The tool goes last: it may contain spaces (`nix run .#home-manager --`), so a final `read` var takes the rest.
[private]
[script]
_meta hostname:
    if ! [[ '{{ hostname }}' =~ ^[a-zA-Z0-9._-]+$ ]]; then
        echo "Not a host name: '{{ hostname }}'" >&2
        exit 1
    fi
    meta=$({{ nixcmd }} eval --raw .#hostMeta --apply 'm: let h = m."{{ hostname }}" or null; in if h == null then "" else "${h.class} ${if h.root then "1" else "0"} ${h.activation} ${h.tool}"')
    if [ -z "$meta" ]; then
        echo "No host '{{ hostname }}' in hosts/ (no host.nix card)." >&2
        exit 1
    fi
    echo "$meta"

# NixOS-only verbs: say so instead of failing on a missing flake attribute.
[private]
[script]
_require-nixos hostname verb:
    meta=$(just _meta {{ hostname }})
    read -r class _ <<<"$meta"
    if [ "$class" != nixos ]; then
        echo "{{ hostname }} is a $class-class host: '{{ verb }}' is nixos-only — use 'just switch'." >&2
        exit 1
    fi

[doc('Build a host (this machine by default), whatever its class')]
[exit-message]
[group('host')]
[script]
build hostname=`just _this-host` *ARGS="":
    meta=$(just _meta {{ hostname }})
    read -r _ _ activation _ <<<"$meta"
    if ! command -v nom >/dev/null; then
        exec nix build ".#$activation" {{ ARGS }}
    fi
    # Determinate Nix logs 5-digit activity types (e.g. 10113) that nom can't parse; drop them before nom reads the log.
    { nix build ".#$activation" --log-format internal-json -v {{ ARGS }} 2>&1 1>&3 \
        | grep --line-buffered -vE '"type":1[0-9]{4}[,}]' | nom --json; } 3>&1

[doc('Print one config value of a host as JSON without building it; an hm. prefix reads its home-manager config')]
[group('host')]
[script]
eval attr hostname=`just _this-host` *ARGS="":
    attr='{{ attr }}'
    valid='^[a-zA-Z0-9._/+"-]+$'
    if ! [[ "$attr" =~ $valid ]]; then
        echo "Not an attribute path: $attr" >&2
        exit 1
    fi
    just _meta {{ hostname }} >/dev/null
    root=$({{ nixcmd }} eval --raw .#hostMeta --apply 'm: m."{{ hostname }}".config')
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
switch hostname=`just _this-host` target='' *ARGS="":
    meta=$(just _meta {{ hostname }})
    read -r class root _ tool <<<"$meta"
    if [ -n '{{ target }}' ]; then
        if [ "$class" != nixos ]; then
            echo "Only a nixos host switches remotely: run 'just switch {{ hostname }}' on {{ target }} itself." >&2
            exit 1
        fi
        nixos-rebuild switch --flake .#{{ hostname }} --use-substitutes --target-host '{{ target }}' --sudo {{ ARGS }}
        exit 0
    fi
    this=$(just _this-host)
    if [ '{{ hostname }}' != "$this" ]; then
        echo "'just switch {{ hostname }}' would apply {{ hostname }} to this machine ($this). To deploy it: just switch {{ hostname }} <ssh target>." >&2
        exit 1
    fi
    if [ "$root" = 1 ]; then sudo="sudo"; else sudo=""; fi
    $sudo $tool switch --flake .#{{ hostname }} {{ ARGS }}
    if [ "$class" = nixos ]; then just _failed-units; fi

[doc('Build + activate a host at next boot (nixos hosts only)')]
[group('host')]
[script]
boot hostname=`just _this-host` *ARGS="":
    just _require-nixos {{ hostname }} boot
    sudo nixos-rebuild boot --flake .#{{ hostname }} {{ ARGS }}

[doc('Build + activate a host until reboot (nixos hosts only)')]
[group('host')]
[script]
test hostname=`just _this-host` *ARGS="":
    just _require-nixos {{ hostname }} test
    sudo nixos-rebuild test --flake .#{{ hostname }} {{ ARGS }}
    just _failed-units

# The home-manager half only, so this is the fast loop for app configs: zeditor, claude, pi, ...
# [no-cd]: the program starts in the directory you ran just from, not the repo.
[arg('app', pattern='[a-zA-Z0-9._+-]+')]
[doc("Run one program with this host's home-manager config applied, sandboxed in a throwaway $HOME (no switch)")]
[group('host')]
[no-cd]
[script]
try app *ARGS="":
    drv=$(just --justfile '{{ justfile() }}' eval 'hm.home.activationPackage.drvPath' | tr -d '"')
    gen=$(nix-build --no-out-link "$drv")
    exec '{{ justfile_directory() }}/scripts/try.sh' "$gen" "{{ app }}" {{ ARGS }}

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
diff hostname=`just _this-host`: (build hostname)
    meta=$(just _meta {{ hostname }})
    read -r class _ _ _ <<<"$meta"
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
tree hostname=`just _this-host` *ARGS="":
    meta=$(just _meta {{ hostname }})
    read -r _ _ activation _ <<<"$meta"
    nix-tree --derivation ".#$activation" {{ ARGS }}

[arg('package', pattern='[a-zA-Z0-9._+-]+')]
[doc('Show why a package is in a nixos host closure (this machine by default)')]
[group('host')]
[script]
why-depends package hostname=`just _this-host`:
    just _require-nixos {{ hostname }} why-depends
    meta=$(just _meta {{ hostname }})
    read -r _ _ activation _ <<<"$meta"
    {{ nixcmd }} why-depends --all ".#$activation" ".#nixosConfigurations.{{ hostname }}.pkgs.{{ package }}"

[arg('username', pattern='[a-z_][a-z0-9_-]*')]
[doc('Create the host card for a new host; deploy-remote or host-enrol gives it keys')]
[group('install')]
new-host hostname username:
    scripts/new-host.sh {{ hostname }} {{ username }}

[arg('target', pattern='[a-zA-Z0-9._@:+-]+')]
[confirm("Deploy " + hostname + " to " + target + "? This will FORMAT disks on the target.")]
[doc('Install a host over ssh with nixos-anywhere (formats the target disks)')]
[group('install')]
deploy-remote hostname target:
    scripts/deploy-remote.sh {{ hostname }} {{ target }}

[arg('target', pattern='[a-zA-Z0-9._@:+-]*')]
[doc('Write hosts/<host>/facter.json from nixos-facter, run here or over ssh on a running target (never reinstalls)')]
[group('install')]
factor hostname=`just _this-host` target='':
    scripts/factor.sh {{ hostname }} '{{ target }}'

[arg('file', pattern='[a-zA-Z0-9._/-]+')]
[doc('Print a secret (PATH to the .age file); needs a master identity')]
[group('secret')]
decrypt file:
    {{ secrets }} decrypt "{{ file }}"

[arg('file', pattern='[a-zA-Z0-9._/-]+')]
[doc('Edit a secret in $EDITOR (PATH to the .age file); needs a master identity')]
[group('secret')]
secret-edit file:
    {{ secrets }} edit "{{ file }}"

[arg('file', pattern='[a-zA-Z0-9._/-]+')]
[doc('Write a secret from stdin (PATH to the .age file) for every host that declares it. Needs no master identity; refuses to overwrite unless force=1')]
[group('secret')]
secret-write file force="":
    {{ secrets }} write {{ if force != "" { "--force" } else { "" } }} "{{ file }}"

# A new value is fatal where the old one encrypts stored data (restic-password,
# zitadel-master): those must never declare `generate`.
[doc('Give secrets that declare `generate` a new random value, or their first (PATHs to the .age files); needs no master identity')]
[group('secret')]
secret-rotate +files:
    {{ secrets }} rotate {{ files }}

[doc('Re-encrypt the secrets whose readers changed (host, identity or master); needs a master identity. Delete secrets/manifest.json first to redo them all')]
[group('secret')]
secret-rekey:
    {{ secrets }} rekey

[doc('List every secret, the hosts that read it and its state (ok, stale, missing); fails unless all are ok')]
[group('secret')]
secret-status:
    {{ secrets }} status

[arg('hostname', pattern='[a-zA-Z0-9._-]+')]
[doc('Give a host fresh age identities: on this machine, or over ssh when ARGS names user@host; --rotate replaces existing ones. Follow with secret-rekey')]
[group('secret')]
host-enrol hostname=`just _this-host` *ARGS:
    {{ secrets }} enrol "{{ hostname }}" {{ ARGS }}

[arg('input', pattern='[a-zA-Z0-9._-]*')]
[doc("Update flake.lock; cache-gated inputs stay put until their build is cached")]
[exit-message]
[group('maintenance')]
[script]
update input='':
    {{ nixcmd }} flake update {{ input }}
    python3 .github/scripts/update_bot.py cache-gate

[doc("Bump the hand-pinned packages in pkgs/ (all, or the named ones)")]
[group('maintenance')]
update-packages *names:
    python3 .github/scripts/update_packages.py {{ prepend("--only ", names) }}

[doc('Format all files using treefmt')]
[group('maintenance')]
fmt:
    {{ nixcmd }} fmt

[doc('Run flake check to validate configuration')]
[exit-message]
[group('maintenance')]
check:
    {{ nixcmd }} flake check

[arg('days', pattern='[0-9]+')]
[confirm("Delete generations and store paths older than " + days + " days?")]
[doc('Collect garbage and delete old generations')]
[group('maintenance')]
[script]
gc days='7':
    sudo nix-collect-garbage --delete-older-than {{ days }}d
    sudo nix-store --optimise

[doc('Remove build results and temporary files')]
[group('maintenance')]
clean:
    rm -rf result result-*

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
