# NixOS Configuration

My NixOS, nix-darwin and standalone home-manager hosts in one flake, with
age secrets that each host decrypts with a key of its own.

## Quick start

`just` lists every recipe.

```bash
just switch                  # Rebuild and switch this machine (any host class)
just switch host user@remote # ...or push a nixos host to a remote
just test                    # Apply until reboot
just build                   # Build without switching
just diff                    # ...and diff the build against the running system
just try zeditor             # One app against the new home-manager config, no switch
just update                  # Update flake inputs
just fmt                     # Format everything
just gc                      # Collect garbage and delete old generations
```

## New machine

```bash
just new-host <hostname> <username>       # the host card
just deploy-remote <hostname> root@<ip>   # nixos-anywhere: makes its keys, rekeys (YubiKey), wipes the target's disks
```

The homelab holds state that has to come back from its backups:
[docs/homelab-rebuild.md](docs/homelab-rebuild.md).

## Secrets

A secret is an age file beside the module that declares it (`age.secrets.foo.file
= ./foo.age`), encrypted to the masters and to each host that declares it;
private keys never enter git. Everything else about secrets is one directory,
`modules/base/secrets/`, and how it works is at the top of its `default.nix`.
Rolling them is in [docs/secret-rotation.md](docs/secret-rotation.md).

```bash
just secret                                       # every secret by name, its state and who reads it
printf '%s' "$value" | just secret set foo        # a value for the hosts that declare `age.secrets.foo`, no YubiKey
just secret edit foo                              # edit in $EDITOR
just secret rotate foo                            # new random value, if it declares `generate`
just secret rekey                                 # after a declaration, host, identity or master changes
just secret check                                 # fails unless everything is readable by who declares it
just secret enrol [host] [user@host] [--rotate]   # fresh age identities for a host
```

Theme: [Flexoki](https://stephango.com/flexoki).
