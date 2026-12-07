# `just secret <verb>`: the recipes of the tool in _cli/. The justfile at the root loads this
# as a module, and a module has its own settings.
#
# A secret goes by its name, the attribute it is declared under (`just secret list`).
# Every recipe is [no-cd]: a path given instead of a name is relative to where just was called.

set no-exit-message

# Run from the flake so it uses the age the lock pins. justfile_directory() is the root's.
cli := "nix --experimental-features 'nix-command flakes' run '" + justfile_directory() + "#age-secrets' -- --root '" + justfile_directory() + "'"

[default]
[doc('Every secret, its state (ok, stale, missing, undeclared) and the hosts that read it')]
[no-cd]
list:
    {{ cli }} list

[doc('Fail unless every secret is ok and every declaring host is enrolled')]
[no-cd]
check:
    {{ cli }} check

[arg('name', pattern='[a-zA-Z0-9._/-]+')]
[doc('Print a secret; needs a master identity')]
[no-cd]
show name:
    {{ cli }} show "{{ name }}"

[arg('name', pattern='[a-zA-Z0-9._/-]+')]
[doc('Edit a secret in $EDITOR; needs a master identity')]
[no-cd]
edit name:
    {{ cli }} edit "{{ name }}"

[arg('name', pattern='[a-zA-Z0-9._/-]+')]
[doc('Give a secret the value on stdin, or typed at a hidden prompt, for every host that declares it. Needs no master identity; refuses to overwrite without --force')]
[no-cd]
set name *flags:
    {{ cli }} set "{{ name }}" {{ flags }}

[arg('names', pattern='[a-zA-Z0-9._/-]+')]
[doc('Give secrets that declare `generate` a new random value, or their first; needs no master identity')]
[no-cd]
rotate +names:
    {{ cli }} rotate {{ names }}

[doc('Re-encrypt the secrets whose readers changed (host, identity or master); needs a master identity. Delete the manifest first to redo them all')]
[no-cd]
rekey:
    {{ cli }} rekey

[doc('Give a host fresh age identities: this machine, or HOST [user@target] over ssh; --rotate replaces existing ones. Follow with rekey')]
[no-cd]
enrol *args:
    {{ cli }} enrol {{ args }}
