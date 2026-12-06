# Rolling secrets

How to replace every secret this repo holds, what each one is wired to, and
how much of it can be scripted. Written 2026-12-05 against the age-native
secrets branch. Nothing here was run against a live host or decrypted: file
contents are inferred from the modules that read them, and every guess is
marked **Confirm**.

## 0. Migrating from agenix (once; delete this section afterwards)

The branch does not build a host until that host is enrolled and the files are
re-encrypted: age refuses to mix post-quantum and classic recipients, so there
is no halfway state. Every step before the switches leaves the running agenix
systems untouched. Work from the dev shell of this checkout (`nix develop`),
which puts age 1.4.0 and age-plugin-yubikey 0.6.0 on PATH.

1. **YubiKey master.** Keep slot 1 (the current identity) until step 4 has run.

   ```bash
   age-plugin-yubikey --generate --slot 2 --pin-policy once --touch-policy cached
   age-plugin-yubikey --identity --slot 2 >secrets/masters/yubikey.identity
   age-plugin-yubikey --list --slot 2 >secrets/masters/yubikey.pub     # must hold one age1tagpq1… line
   ```

   Not `--pin-policy never`, which is what slot 1 has today: a YubiKey cannot
   hold ML-KEM keys yet, so the plugin stores that half as data on the key, in
   plaintext unless a PIN seals it (touch does not protect it). On a YubiKey 5
   the PIN is asked once per plug-in, not per file; using another applet such as
   FIDO2 ends that session. `cached` touch is one touch per 15 seconds of rekeying.

2. **Backup master.** Private half to Bitwarden, nowhere else.

   ```bash
   age-keygen -pq -o "$XDG_RUNTIME_DIR/backup.txt"        # tmpfs
   age-keygen -y "$XDG_RUNTIME_DIR/backup.txt" >secrets/masters/backup.pub
   # paste the file into Bitwarden, then:
   rm "$XDG_RUNTIME_DIR/backup.txt"
   ```

3. **Enrol every host.** Only writes `/etc/age/*.identity` (macbook and dev-ao:
   `~/.config/age/identity`) and the public halves here.

   ```bash
   just host-enrol desktop
   just host-enrol homelab nickolaj@homelab        # likewise minilab, laptop, work, desktop-wsl, macbook
   just host-enrol dev-ao nij@dev.ao
   ```

   A host that is offline can wait: only its own build fails until it is enrolled and rekeyed.

4. **Convert.** With the YubiKey in: `just secret-rekey`. It reads each file
   with the old identity (`secrets/masters/yubikey-legacy.identity`, slot 1) and
   writes it for the new masters and hosts. It stops at the first file it cannot
   read and the next run picks up the rest. Then `just secret-status` (everything
   `ok`) and `just build <host>` for each host. Before going on, prove both new
   masters read a converted file; the old identity no longer can:

   ```bash
   just decrypt secrets/exa-api-key.age | wc -c                         # YubiKey, slot 2
   AGE_SECRETS_IDENTITY=/path/on/tmpfs/backup.txt just decrypt secrets/exa-api-key.age | wc -c
   ```

5. **Switch each host**, then check on it:

   ```bash
   sudo ls /run/secrets && systemctl --user status age-secrets   # macbook: ls "$(getconf DARWIN_USER_TEMP_DIR)secrets"
   test ! -L ~/.ssh/id_ed25519 && ssh-keygen -y -f ~/.ssh/id_ed25519 | cut -d' ' -f1-2
   ```

   The macOS half (a launchd agent, log in `~/Library/Logs/age-secrets/`) was
   only ever evaluated, never run: check macbook first-hand. A rollback to the
   previous generation still works; it carries its own agenix files.

6. **Retire the old roots** once every host has switched and rebooted cleanly:
   `git rm secrets/masters/yubikey-legacy.identity`, clear YubiKey slot 1, and
   keep the old X25519 backup key only as long as you might need to read history.

7. Roll everything, in the order below. `secrets/hosts/*/id_ed25519.age` are
   gone from the tree but not from history: section 4 comes first.

## 1. Why, and in what order

Everything under `secrets/` has been public ciphertext, encrypted to
pre-quantum recipients (YubiKey P-256, X25519, per-host Ed25519). Git history
cannot be recalled from clones and archives. So after the migration every
value that was ever committed is treated as disclosed-in-waiting, and two
different operations apply:

- **Rekey** (`just secret-rekey`): same plaintext, new recipient set. Protects
  the ciphertext committed from now on. Does nothing for the copy in history.
- **Roll** (this document): a new value at the issuer, the old one revoked.
  The only thing that makes the old ciphertext worthless.

Roll only after the migration has landed (post-quantum masters, every host
enrolled, everything rekeyed). A value rolled before that is published again
under the old recipients.

Order, by blast radius and by what depends on what:

1. **Masters** (YubiKey hybrid identity, offline backup key). They decrypt everything.
2. **Host identities** (`just host-enrol`). They decrypt what a host is given.
3. **SSH keys.** Each host's private key sat in git as `secrets/hosts/<host>/id_ed25519.age`
   and is both its sshd host key and its user's login key: shell on every trusted
   host, GitHub push, nixbuild.net.
4. **Credentials that reach infrastructure or run code:** Scaleway (work
   production), kubeconfigs, the AO SSH key, `atticd-env` (whoever mints a push
   token feeds every host's binary cache), the oauth2-proxy cookie secret (forges
   SSO sessions), the Tailscale OAuth secret, B2 and restic, the GHCR token, the
   GitHub token in `glance-env`, the login password hash.
5. **Internet-facing service secrets:** CouchDB admin and device passwords,
   Phoenix, Sonarr/Radarr API keys (`/api` bypasses SSO), the customer preview password.
6. **Loopback-only service passwords:** database roles, mosquitto.
7. **Metered API keys:** the AI providers, Exa, Grafana tokens, the Discord webhook.

Steps 1 to 3 are sequential. Within 4 to 7 every item is independent unless
section 2 links it to another. Work-owned items need their owner; start those
conversations first, they have the longest lead time.

## 2. How the layers depend on each other

### Trust chain

```mermaid
flowchart TD
  yk["YubiKey master<br/>secrets/masters/*.pub"]
  bk["Backup master<br/>private half in Bitwarden"]
  sysid["Host system identity<br/>/etc/age/system.identity"]
  usrid["Host user identity<br/>/etc/age/user.identity or ~/.config/age/identity"]
  files["secrets/**/*.age<br/>secrets/manifest.json"]
  sys["/run/secrets/NAME<br/>system services"]
  usr["$XDG_RUNTIME_DIR/secrets/NAME<br/>home-manager programs"]
  issuer["Issuer<br/>service, console, or random"]

  yk -->|"decrypt: edit, rekey, decrypt"| files
  bk -->|"decrypt: break glass"| files
  files -->|"activation"| sys
  files -->|"user service"| usr
  sysid --> sys
  usrid --> usr
  issuer -->|"secret-write / secret-rotate"| files
```

- A file is encrypted to every master plus each host identity that declares it
  (`secrets/manifest.json` records who). Writing needs only public keys, so
  `secret-write` and `secret-rotate` work without the YubiKey. Reading or
  changing recipients needs a master.
- **Rolling a master:** add the new `secrets/masters/<name>.pub`, run
  `just secret-rekey` while the old identity can still decrypt, then remove the
  old one and rekey again. Losing every master at once means re-entering every
  secret from its issuer; hosts keep decrypting what they already have.
- **Rolling a host identity:** `just host-enrol <host> [user@target] --rotate`,
  then `just secret-rekey`, then switch that host. The identity file keeps the
  key it replaces as a second identity, so the host goes on decrypting what is
  deployed, reboots included, until the rekeyed files arrive. The next rotation
  drops that older key.
- A rolled master or host identity does not retire old ciphertext. If a key is
  believed stolen (not merely old), every value it could read gets rolled too.

### SSH

```mermaid
flowchart LR
  key["host key = user key<br/>/etc/ssh/ssh_host_ed25519_key<br/>~/.ssh/id_ed25519"]
  pub["secrets/hosts/HOST/id_ed25519.pub"]
  fleet["authorized_keys on every host<br/>fireproof.trusted"]
  gh["GitHub account keys"]
  nb["nixbuild.net account<br/>hosts/desktop/nixbuild.nix"]
  kh["known_hosts on every client"]

  key --> pub --> fleet
  key --> gh
  key --> nb
  key --> kh
```

- `modules/system/ssh.nix` builds every host's `authorized_keys` from
  `secrets/backup-key.pub`, the phone's key, and `id_ed25519.pub` of each host
  whose card sets `fireproof.trusted`. Changing one host's `.pub` therefore
  needs a switch on **every** host before the new key works everywhere.
- The same key material is the sshd host key, so clients hold it in
  `known_hosts` (nothing in the repo pins it except nixbuild's own key).
- The break-glass key (`secrets/backup-key.pub`), the phone key and
  `secrets/herdr-mobile.pub` never had a private half in git. No roll needed for this event.
- The AO key (`secrets/ssh-key-ao.age`) is a separate, work-owned key loaded
  beside this one; it rolls on its owner's schedule (6.5).

### Homelab service chains

```mermaid
flowchart TD
  zm["zitadel-master"] --> zdb["Zitadel database<br/>clients, signing keys, users"]
  zdb --> o2p["oauth2-proxy-keyfile<br/>client secret + cookie secret"]
  o2p --> gated["SSO-gated vhosts<br/>arr, glance, zigbee, navidrome, shelfmark"]
  zdb --> romm["romm-env<br/>OIDC client"]
  zdb --> nc["Nextcloud sociallogin<br/>client secret in Nextcloud's DB"]

  mz["mosquitto-zigbee2mqtt"] <-->|"same value"| z2m["zigbee2mqtt-secret.yaml<br/>password"]
  mh["mosquitto-ha"] <-->|"same value"| ha["Home Assistant MQTT integration<br/>.storage, set in the UI"]

  ca["couchdb-admin"] --> prov["couchdb-obsidian-provision"]
  dev["obsidian/DEVICE.age"] --> prov
  dev --> seed["device: plugin data.json<br/>seeded once"]
  pp["obsidian/passphrase.age"] --> seed

  at["atticd-env<br/>token signing secret"] --> tok["issued tokens"]
  tok --> ci["GitHub Actions ATTIC_TOKEN"]
  tok --> push["attic login on pushing machines"]
  ck["cache signing key<br/>in atticd's database"] --> tpk["trusted-public-keys<br/>modules/base/nix.nix"]

  ps["phoenix-env<br/>PHOENIX_SECRET"] --> pk["phoenix-client-key.age<br/>system API key"]
  ak["sonarr / radarr API keys"] --> rec["recyclarr"]
  ak --> apps["Prowlarr, Bazarr, ...<br/>set in their UIs"]
  rp["restic-password + restic-env"] --> repo["b2:fireproof-backup"]
```

- **Zitadel.** The master key encrypts secrets inside Zitadel's database; it is
  useless without that database and the database is unreadable without it.
  Client secrets are issued by Zitadel and held by oauth2-proxy
  (`oauth2-proxy-keyfile`), RomM (`romm-env`) and Nextcloud (in its own DB, not
  this repo). The oauth2-proxy cookie secret is independent of Zitadel.
- **MQTT.** Each mosquitto user's password exists twice: in the mosquitto file
  and at its client. For Zigbee2MQTT both halves are in this repo; for Home
  Assistant the client half lives in HA's `.storage`.
- **Obsidian.** The homelab enumerates `secrets/obsidian/*.age` (all but
  `passphrase`) and makes one CouchDB user per file. A device reads the same
  file home-manager-side and seeds the plugin's `data.json` once. The E2EE
  passphrase never reaches the server.
- **Attic.** `atticd-env` signs access tokens; the cache's NAR signing key is a
  separate keypair in atticd's database, trusted by every host through
  `trusted-public-keys`. A stolen token secret lets someone push paths that
  atticd then signs with the trusted key.
- **Tailscale.** `tailscale-authkey` is an OAuth client secret used only to
  enrol a node. Enrolled nodes hold their own node keys in `/var/lib/tailscale`
  and are unaffected when it is rolled.
- **Login password.** `users.mutableUsers` is not disabled anywhere, so
  `hashedPasswordFile` only seeds a newly created account. Existing hosts keep
  whatever `passwd` last set.
- **LUKS.** `secrets/luks-password.age` is fed to disko at install by
  `scripts/deploy-remote.sh`. Installed hosts hold the passphrase in their own
  LUKS header.

### In the picture but not in the repo

| Thing                                  | Where                                                                                              | Relation                                       |
| -------------------------------------- | -------------------------------------------------------------------------------------------------- | ---------------------------------------------- |
| sshd host keys                         | `/etc/ssh/ssh_host_*`                                                                              | The Ed25519 one was in git (section 4)         |
| ACME account and certificate keys      | `/var/lib/acme`                                                                                    | Never in git; reissued by lego                 |
| Tailscale node keys                    | `/var/lib/tailscale`                                                                               | Never in git                                   |
| Attic cache signing key                | atticd's database                                                                                  | Trusted via `modules/base/nix.nix`             |
| Data encrypted by a repo secret        | Zitadel DB, Phoenix DB, the restic repository, LiveSync vault data, possibly Payload and Navidrome | Rolling the repo secret does not re-encrypt it |
| Credentials set in app UIs             | HA `.storage`, Nextcloud, Prowlarr, Bazarr, Jellyfin, Immich                                       | Updated by hand when their counterpart rolls   |
| GitHub Actions secrets                 | `ATTIC_TOKEN`, `BOT_TOKEN`, `CLAUDE_CODE_OAUTH_TOKEN`, `HOMELAB_DOMAIN`                            | `ATTIC_TOKEN` is derived from `atticd-env`     |
| Backup master key, break-glass SSH key | Bitwarden                                                                                          | Roots of recovery                              |

## 3. Conventions used below

```bash
# One value, typed at a hidden prompt (no shell history, no clipboard):
systemd-ask-password "new value:" | just secret-write secrets/<file>.age force=1
# One value from the clipboard (macOS: pbpaste):
wl-paste -n | just secret-write secrets/<file>.age force=1
# A file with several values (env, yaml): change one line. Needs the YubiKey.
just secret-edit secrets/<file>.age
# A secret this repo invents (declares `generate`):
just secret-rotate secrets/<file>.age
# Who reads what, and what is stale:
just secret-status
```

- Keep the old file's shape. Variable names: `just decrypt <path> | cut -d= -f1`.
  Trailing newline: `just decrypt <path> | tail -c1 | od -An -c`.
- Commit the `.age` file together with `secrets/manifest.json`.
- **Deploy** means: you run `just switch <host>` on the host, or
  `just switch <host> user@target` for a NixOS host. Switching is always your call.
- **A switch re-decrypts, and restarts only what a secret names.** The plaintext
  path does not change, so a unit restarts on its own only where the declaration
  lists it in `restartServices`: today alloy, atticd, couchdb and its
  provisioning unit, glance, home-assistant, mosquitto, navidrome, oauth2-proxy,
  docker-phoenix and zigbee2mqtt. For those the `systemctl restart` in a
  procedure below is already done by the switch; for everything else it is still
  yours to run. A rekey changes the file too, so it restarts the same services at
  the next switch. One-shot timers (restic, recyclarr, the health checks) read
  the file on their next run.
- Home-manager secrets are read when the program runs; no restart unless noted.

Host groups (from the host cards; `just secret-status` is authoritative):

| Group       | Hosts                                                         | Gate                                          |
| ----------- | ------------------------------------------------------------- | --------------------------------------------- |
| **nixos**   | desktop, desktop-wsl, homelab, laptop, minilab, work          | every NixOS host (system side)                |
| **agents**  | desktop, desktop-wsl, homelab, laptop, macbook, minilab, work | `dev.enable` and `trusted` (home-manager)     |
| **workdev** | desktop, desktop-wsl, dev-ao, laptop, macbook, work           | `dev.enable` and `work.enable` (home-manager) |

Automation levels:

- **auto**: a random value this repo could invent. With a `generate` template, `just secret-rotate` does the whole roll bar the restart.
- **scriptable**: the issuer has a CLI or API that mints and revokes.
- **manual**: a web console, or another person.

## 4. SSH keys

Every host's key was committed (encrypted) as `secrets/hosts/<host>/id_ed25519.age`.
Roll both uses of it, one host at a time. Precondition: the host has switched to
the age-native configuration and `~/.ssh/id_ed25519` is a real file
(`test ! -L ~/.ssh/id_ed25519`); before that, `modules/system/ssh.nix` still
copies the host key into place.

Key type: `ed25519` below matches the file name `modules/system/ssh.nix`
hard-codes and what GitHub and nixbuild.net accept. Moving the fleet to another
type is a separate change.

**User key** (on host `H`, as the user):

```bash
ssh-keygen -t ed25519 -N '' -C "$USER@H" -f ~/.ssh/id_ed25519.next
cp ~/.ssh/id_ed25519.next.pub ~/nixos/secrets/hosts/H/id_ed25519.pub   # or into the checkout you deploy from; commit it
gh ssh-key add ~/.ssh/id_ed25519.next.pub --title "H $(date +%F)"       # old key still authenticates gh
```

1. Deploy **every** NixOS and macOS host (they now authorize the new key and
   drop the old one). From `H` this still works with the old key: each target
   accepts it until its own switch completes.
2. desktop only: add the new public key to the nixbuild.net account
   (`hosts/desktop/nixbuild.nix` uses `~/.ssh/id_ed25519`).
3. Swap and reload:

   ```bash
   mv ~/.ssh/id_ed25519.next ~/.ssh/id_ed25519 && rm ~/.ssh/id_ed25519.next.pub
   ssh-add -D && ssh-add ~/.ssh/id_ed25519
   ```

4. Verify: `ssh -T git@github.com`, `ssh homelab true`, a remote build on desktop.
5. Revoke: `gh ssh-key list`, `gh ssh-key delete <id>`; remove the old key from
   nixbuild.net and from any server outside this repo that listed it
   (**Confirm:** `mac.ao` and other AO hosts use this key as the fallback identity).

**sshd host key** (on host `H`, after its user key is rolled):

```bash
sudo rm /etc/ssh/ssh_host_ed25519_key /etc/ssh/ssh_host_ed25519_key.pub
sudo ssh-keygen -t ed25519 -N '' -f /etc/ssh/ssh_host_ed25519_key
sudo systemctl restart sshd
ssh-keygen -lf /etc/ssh/ssh_host_ed25519_key.pub    # fingerprint to compare on clients
```

On every client: `ssh-keygen -R <name or address>` for each name `H` is reached
by (the `programs.ssh` aliases in `modules/system/ssh.nix`), then reconnect and
compare the fingerprint. macOS: Remote Login regenerates a missing key on the
next connection.

**dev-ao** uses the box's own `~/.ssh/id_rsa`; `secrets/hosts/dev-ao/id_ed25519.pub`
is that RSA key. **Confirm:** what `secrets/hosts/dev-ao/id_ed25519.age` held. If
it was that private key, roll it the same way and tell the box's owner.

Level: scriptable per host; the fleet-wide switch and the GitHub and nixbuild
steps keep it from being one command.

## 5. Catalogue

55 files. "Level" is the best case; flags: **stateful** (rolling changes or
strands stored data), **shared** (needs someone else), **disclosure** (not a
credential; rolling cannot undo it), **undeclared** (no module reads it).

| File (`secrets/…`)                                              | What                                                  | Consumers                                                                        | Issuer                                     | Level                            |
| --------------------------------------------------------------- | ----------------------------------------------------- | -------------------------------------------------------------------------------- | ------------------------------------------ | -------------------------------- |
| `hashed-user-password.age`                                      | Login password hash                                   | nixos · `modules/system/user.nix`                                                | in-house (`mkpasswd`)                      | scriptable                       |
| `tailscale-authkey.age`                                         | Tailscale OAuth client secret, `tag:fireproof`        | desktop, homelab, laptop, minilab · `modules/system/tailscale.nix`               | Tailscale                                  | manual                           |
| `hosts-private.age`                                             | `/etc/hosts` block of private addresses               | nixos · `modules/system/hosts.nix`                                               | in-house                                   | **disclosure**                   |
| `luks-password.age`                                             | Disk passphrase used at install                       | `scripts/deploy-remote.sh`                                                       | in-house                                   | scriptable, per host             |
| `tunnel-home.age`                                               | Body of the `tunnel-home` script                      | desktop · `modules/scripts/default.nix`                                          | in-house                                   | **disclosure**                   |
| `hosts/homelab/atticd-env.age`                                  | Attic token signing secret                            | homelab · `modules/homelab/attic.nix`                                            | in-house                                   | auto, then re-issue tokens       |
| `hosts/homelab/oauth2-proxy-keyfile.age`                        | OIDC client id + secret, cookie secret                | homelab · `modules/homelab/sso/proxy.nix`                                        | Zitadel + in-house                         | scriptable                       |
| `hosts/homelab/zitadel-master.age`                              | Zitadel master key                                    | homelab · `modules/homelab/sso/zitadel.nix`                                      | in-house                                   | manual, **stateful**             |
| `hosts/homelab/couchdb-admin.age`                               | CouchDB `[admins]` snippet                            | homelab · `modules/homelab/obsidian-sync.nix`                                    | in-house (`generate`)                      | auto                             |
| `hosts/homelab/phoenix-env.age`                                 | `PHOENIX_SECRET`, initial admin password              | homelab · `modules/homelab/phoenix.nix`                                          | in-house                                   | auto, **stateful**               |
| `hosts/homelab/sonarr-api-key.age`                              | Sonarr API key                                        | homelab · `modules/homelab/recyclarr.nix`                                        | Sonarr                                     | scriptable                       |
| `hosts/homelab/radarr-api-key.age`                              | Radarr API key                                        | homelab · `modules/homelab/recyclarr.nix`                                        | Radarr                                     | scriptable                       |
| `hosts/homelab/restic-password.age`                             | restic repository password                            | homelab · `modules/homelab/restic.nix`                                           | in-house                                   | scriptable, **stateful**         |
| `hosts/homelab/restic-env.age`                                  | Backblaze B2 application key                          | homelab · `modules/homelab/restic.nix`                                           | Backblaze                                  | scriptable                       |
| `hosts/homelab/ghcr-pull-token.age`                             | GitHub token, package read                            | homelab · `modules/homelab/bm-cms`, `bm-preview`                                 | GitHub                                     | manual                           |
| `hosts/homelab/glance-env.age`                                  | `GITHUB_TOKEN`, `LINEAR_API_KEY`, location, work URLs | homelab · `modules/homelab/glance`                                               | GitHub, Linear                             | manual, part **disclosure**      |
| `hosts/homelab/grafana-cloud-env.age`                           | Grafana Cloud push URLs, users, tokens                | homelab · `modules/homelab/alloy.nix`                                            | Grafana Cloud                              | scriptable                       |
| `hosts/homelab/discord-webhook-sys-info.age`                    | `DISCORD_WEBHOOK_SYS_INFO`                            | homelab · `notify.nix`, `home-assistant/hass.nix`, `health.nix`, `nextcloud.nix` | Discord                                    | manual                           |
| `hosts/homelab/romm-env.age`                                    | DB password, app secret, OIDC client, provider keys   | homelab · `modules/homelab/romm.nix`                                             | mixed                                      | mixed                            |
| `hosts/homelab/grimmory-env.age`                                | `DATABASE_PASSWORD`                                   | homelab · `modules/homelab/grimmory.nix`                                         | in-house                                   | auto                             |
| `hosts/homelab/bm-cms-env.age`                                  | DB password + URI, CMS secret                         | homelab · `modules/homelab/bm-cms`                                               | in-house                                   | auto, part **stateful**          |
| `hosts/homelab/bm-preview-env.age`                              | `PREVIEW_SECRET`                                      | homelab · `modules/homelab/bm-preview`                                           | in-house                                   | auto                             |
| `hosts/homelab/bm-preview-htpasswd.age`                         | Customer's basic-auth line                            | homelab · `modules/homelab/bm-preview`                                           | in-house                                   | manual, **shared**               |
| `hosts/homelab/navidrome-env.age`                               | Navidrome environment                                 | homelab · `modules/homelab/navidrome.nix`                                        | **Confirm**                                | **Confirm**                      |
| `hosts/homelab/mosquitto-zigbee2mqtt.age`                       | Broker password, user `zigbee2mqtt`                   | homelab · `home-assistant/mqtt.nix`, `_z2m-mqtt.nix`                             | in-house                                   | auto                             |
| `hosts/homelab/mosquitto-ha.age`                                | Broker password, user `homeassistant`                 | homelab · `home-assistant/mqtt.nix`                                              | in-house                                   | auto + UI step                   |
| `hosts/homelab/zigbee2mqtt-secret.yaml.age`                     | `password`, `network_key`, `frontend_token`           | homelab · `home-assistant/mqtt.nix`                                              | in-house                                   | auto, `network_key` **stateful** |
| `hosts/homelab/hass.yaml.age`                                   | HA `secrets.yaml`: latitude, longitude, elevation     | homelab · `home-assistant/hass.nix`                                              | in-house                                   | **disclosure**                   |
| `obsidian/desktop.age`, `laptop.age`, `macbook.age`, `work.age` | Per-device CouchDB password                           | homelab + that device · `obsidian-sync.nix`, `programs/obsidian/livesync.nix`    | in-house (`generate`)                      | auto + device step               |
| `obsidian/phone.age`                                            | Phone's CouchDB password                              | homelab; typed into the phone                                                    | in-house (`generate`)                      | auto + manual entry              |
| `obsidian/minilab.age`                                          | CouchDB user for minilab                              | homelab only                                                                     | in-house (`generate`)                      | **Confirm** still needed         |
| `obsidian/passphrase.age`                                       | LiveSync E2EE passphrase                              | desktop, laptop, macbook, work · `programs/obsidian/livesync.nix`                | in-house (by hand)                         | manual, **stateful**             |
| `anthropic-api-key.age`                                         | Anthropic API key                                     | agents · `modules/programs/pi`                                                   | Anthropic                                  | manual                           |
| `anthropic-console-session.age`                                 | Console `sessionKey` cookie                           | agents · `modules/programs/ai-usage.nix`                                         | Anthropic                                  | manual                           |
| `exa-api-key.age`                                               | Exa API key                                           | agents · `modules/programs/pi`                                                   | Exa                                        | manual                           |
| `opencode-go-api-key.age`                                       | OpenCode Go key                                       | agents · `agents.nix`, `ai-usage.nix`                                            | OpenCode                                   | manual                           |
| `command-code-api-key.age`                                      | Command Code key                                      | agents · `agents.nix`, `ai-usage.nix`                                            | Command Code                               | manual                           |
| `kimi-coding-api-key.age`                                       | Kimi Code plan key                                    | agents · `agents.nix`                                                            | Kimi                                       | manual                           |
| `tensorx-api-key.age`                                           | TensorX key                                           | agents · `agents.nix`                                                            | TensorX                                    | manual                           |
| `typesafe-api-key.age`                                          | typesafe key                                          | agents · `agents.nix`                                                            | typesafe                                   | manual                           |
| `phoenix-client-key.age`                                        | Phoenix system API key                                | agents · `modules/programs/phoenix-client.nix`                                   | own Phoenix                                | manual                           |
| `grafana-homelab-env.age`                                       | Grafana URL + service-account token                   | agents · `modules/programs/mcp.nix`                                              | Grafana Cloud                              | scriptable                       |
| `spotify-player.age`                                            | Cached Spotify credentials                            | desktop, laptop, work · `modules/programs/spotify.nix`                           | Spotify                                    | manual                           |
| `turbo-signature-key.age`                                       | Turbo remote-cache signing key                        | every dev host incl. dev-ao · `modules/programs/javascript.nix`                  | in-house, shared with the agents repo's CI | auto + CI secret                 |
| `ssh-key-ao.age`                                                | Shared AO SSH private key                             | desktop, desktop-wsl, laptop, macbook, work, dev-ao · `modules/system/ssh.nix`   | work                                       | manual, **shared**               |
| `k8s/ao-dev.age`, `k8s/ao-prod.age`                             | AO kubeconfigs                                        | workdev · `modules/programs/k8s.nix`                                             | work                                       | **shared**                       |
| `scaleway/config.age`                                           | `scw` config, both profiles' API key                  | workdev · `modules/programs/scaleway.nix`                                        | Scaleway IAM (work org)                    | scriptable, **shared**           |
| `grafana-mcp-env.age`                                           | Work Grafana URL + token                              | desktop, dev-ao, macbook, work · `modules/programs/mcp.nix`                      | work Grafana                               | **shared**                       |
| `kagi-api-key.age`                                              | Kagi API key                                          | none                                                                             | Kagi                                       | **undeclared**                   |
| `hosts/desktop/generated/paseo-env.age`                         | unknown                                               | none                                                                             | unknown                                    | **undeclared**                   |
| `yubikey-identity.age`                                          | unknown, passphrase-encrypted                         | none                                                                             | unknown                                    | **undeclared**                   |

## 6. Procedures

Each follows the same arc: issue new, write, deploy, restart, verify, revoke
old. Only the differences are spelled out.

### 6.1 Base and infrastructure

**`tailscale-authkey.age`**

1. Tailscale admin console, Settings, trust credentials (OAuth clients): create
   a client with the `auth_keys` scope and `tag:fireproof`, as the current one has.
2. `systemd-ask-password | just secret-write secrets/tailscale-authkey.age force=1`.
   Keep any `?ephemeral=…&preauthorized=…` suffix the old value carries (**Confirm** with `just decrypt`).
3. Deploy desktop, homelab, laptop, minilab. Nothing restarts; the key is only read by a node that is logged out.
4. Revoke the old client. Then review the machine list for `tag:fireproof`
   nodes you do not recognise: `tailscale0` is a trusted firewall interface on auto-enrolled hosts.

Nothing breaks in between. Manual; the Keys API can create OAuth clients for a
caller holding the `oauth_keys` scope (**Confirm** the request body in the API reference before scripting).

**`hashed-user-password.age`**

```bash
mkpasswd -m yescrypt | just secret-write secrets/hashed-user-password.age force=1   # prompts on the terminal
```

Deploy each NixOS host, then apply the hash there, because the file only seeds new accounts:

```bash
sudo sh -c 'printf "%s:%s\n" "$SUDO_USER" "$(cat /run/secrets/hashed-user-password)" | chpasswd -e'
```

The old hash allows offline guessing: stop using the old password everywhere,
including for sudo and anywhere it was reused. macbook and dev-ao accounts are
not managed here.

**`luks-password.age`**

On each encrypted host (laptop, minilab, work: `/dev/disk/by-partlabel/disk-main-luks`;
desktop: the device in `hosts/desktop/filesystems.nix`):

```bash
sudo cryptsetup luksChangeKey <device>     # asks for the old, then the new passphrase
```

Then store the install-time value, **without a trailing newline** (disko uses the
file as a key file, where a newline would be part of the key):

```bash
systemd-ask-password "new LUKS passphrase:" | tr -d '\n' | just secret-write secrets/luks-password.age force=1
```

Exposure needs the disk or an image of it. `luksChangeKey` keeps the volume
key: a header copied earlier still opens with the old passphrase; only
`cryptsetup reencrypt` changes that. TPM2 slots are untouched.

**`hosts-private.age`, `tunnel-home.age`** are disclosures: addresses and
network layout. Nothing to revoke. Renumbering what you control is the only
remedy; otherwise treat the content as known and keep sealing future edits.
**Confirm** `tunnel-home` embeds no credential; if it does, roll that at its issuer.

### 6.2 Homelab services

All consumed on homelab. Deploy = `just switch homelab` there or
`just switch homelab <user@target>`.

**`atticd-env.age`**

```bash
printf 'ATTIC_SERVER_TOKEN_RS256_SECRET_BASE64=%s\n' "$(openssl genrsa -traditional 4096 | base64 -w0)" \
  | just secret-write secrets/hosts/homelab/atticd-env.age force=1
```

**Confirm** the variable name first (`RS256` vs the older `HS256`); if the file
holds more lines, use `just secret-edit`. Deploy, `sudo systemctl restart atticd`.
Every issued token is now void. Re-issue:

```bash
sudo atticd-atticadm make-token --sub ci --validity 1y --pull nixos --push nixos \
  | gh secret set ATTIC_TOKEN -R nickolaj-jepsen/nixos
attic login <name> https://attic.<domain> <token>      # on each machine that pushes
```

Pulls keep working (the cache is public to read); pushes fail until re-issued.
If a token is believed to have been abused, also replace the cache keypair
(`attic cache configure nixos --regenerate-keypair`, check `--help`), update
`trusted-public-keys` in `modules/base/nix.nix`, and deploy every host.

**`oauth2-proxy-keyfile.age`** (`OAUTH2_PROXY_CLIENT_ID`, `OAUTH2_PROXY_CLIENT_SECRET`, `OAUTH2_PROXY_COOKIE_SECRET`)

```bash
openssl rand -base64 32 | tr -- '+/' '-_'      # new cookie secret
```

Client secret: Zitadel console, the oauth2-proxy application, regenerate client
secret. Scriptable with a service-user token:
`POST https://sso.<domain>/management/v1/projects/<project>/apps/<app>/oidc_config/_generate_client_secret`
(check against the running Zitadel version). Then `just secret-edit`, deploy,
`sudo systemctl restart oauth2-proxy`. Zitadel holds one secret per client, so
every gated vhost fails between regenerating and restarting; a new cookie secret logs everyone out.

**`zitadel-master.age`** has no documented in-place rotation; a database opened
with a different key cannot read its own secrets. The key is useless without
the database (live Postgres, or its dump in the backups). Choices:

- Keep it, and treat "master key + a database copy" as the thing to protect.
- Rebuild: new key, empty database, first-instance setup, recreate users and
  every client, then roll `oauth2-proxy-keyfile`, the RomM OIDC lines and
  Nextcloud's sociallogin secret. The bootstrap password in
  `modules/homelab/sso/zitadel.nix` is public and must be changed at first login, as it enforces.

Never give this file a `generate` template.

**`couchdb-admin.age`**

```bash
just secret-rotate secrets/hosts/homelab/couchdb-admin.age
```

Deploy, then:

```bash
sudo systemctl restart couchdb couchdb-obsidian-provision
journalctl -u couchdb-obsidian-provision -n 20
```

**Confirm:** CouchDB writes the hashed admin password into its writable config
(`services.couchdb.configFile`, by default `/var/lib/couchdb/local.ini`), which
takes precedence over the secret file. If the provision unit now gets 401s,
delete the `admin =` line under `[admins]` in that file and restart again.
CouchDB is public, so do this early.

**`phoenix-env.age`**: `PHOENIX_SECRET=$(openssl rand -hex 32)` via
`just secret-edit`, deploy, `sudo systemctl restart docker-phoenix`. Per the
module comment this voids sessions and API keys and makes stored provider
credentials unreadable: afterwards create a new system API key, roll
`phoenix-client-key.age` (6.4), and re-enter provider credentials in the UI.
The admin password line only applies at first start; change the admin password
in the UI. **Confirm** the full variable list.

**`sonarr-api-key.age`, `radarr-api-key.age`**: in the app, Settings, General,
Security, regenerate the API key (or stop the service, replace `<ApiKey>` in its
`config.xml`, start it). Then:

```bash
wl-paste -n | just secret-write secrets/hosts/homelab/sonarr-api-key.age force=1
```

Deploy, `sudo systemctl start recyclarr`, and update every app that talks to it
(Prowlarr's app list, Bazarr, anything else set in a UI). No overlap: those
break until updated. `/api` is reachable without SSO (`modules/homelab/arr.nix`),
so this key is the only gate.

**`restic-password.age`** (procedure only; the backup design is a separate change)

```bash
# on homelab; the deployed password is still the old one
umask 077; openssl rand -base64 32 > /dev/shm/restic-next
sudo restic-homelab key add --new-password-file /dev/shm/restic-next
sudo restic-homelab key list                      # note the old key's ID
# on the machine with the checkout
ssh homelab cat /dev/shm/restic-next | just secret-write secrets/hosts/homelab/restic-password.age force=1
ssh homelab shred -u /dev/shm/restic-next
```

Deploy, `sudo restic-homelab snapshots`, then `sudo restic-homelab key remove <old ID>`.
This changes who can open the repository, not its master key: whoever combined
the old password with bucket access keeps what they copied. `restic-homelab` is
the wrapper `services.restic.backups.homelab` installs (**Confirm** it is on PATH).

**`restic-env.age`** (`B2_ACCOUNT_ID`, `B2_ACCOUNT_KEY`; **Confirm** names)

```bash
b2 key create --bucket fireproof-backup restic-homelab-$(date +%F) \
  listBuckets,listFiles,readFiles,writeFiles,deleteFiles
printf 'B2_ACCOUNT_ID=%s\nB2_ACCOUNT_KEY=%s\n' <keyID> <applicationKey> \
  | just secret-write secrets/hosts/homelab/restic-env.age force=1
```

Deploy, `sudo restic-homelab snapshots`, then `b2 key delete <old keyID>`. Both keys work in between.

**`ghcr-pull-token.age`**: GitHub, Settings, Developer settings, personal access
tokens: a token with only `read:packages`. Write, deploy,
`sudo systemctl restart docker-bm-cms docker-bm-preview` (login happens at unit
start), delete the old token. Running containers are unaffected in between.
GitHub has no API for minting these.

**`glance-env.age`**: `just secret-edit`. `GITHUB_TOKEN` (**Confirm** its scopes;
the widgets only read pull requests) and `LINEAR_API_KEY` (Linear, Settings,
Security & access, personal API keys) are created and revoked by hand.
`WEATHER_LOCATION` and the `URL_*` values are disclosures. Deploy,
`sudo systemctl restart glance`.

**`grafana-cloud-env.age`**: Grafana Cloud portal, access policies, add a token
to the policy the current one belongs to; replace `PROM_TOKEN` and `LOKI_TOKEN`
with `just secret-edit`; deploy; `sudo systemctl restart alloy`; confirm fresh
samples in Explore; delete the old token. The access-policy token API does the
same given an org token with `accesspolicies:write`. The tokens can only push.

**`discord-webhook-sys-info.age`**: in the channel's settings, Integrations,
Webhooks, create a new one.

```bash
printf 'DISCORD_WEBHOOK_SYS_INFO=%s\n' "$(wl-paste -n)" \
  | just secret-write secrets/hosts/homelab/discord-webhook-sys-info.age force=1
```

Deploy, `sudo systemctl restart home-assistant` (the other readers are
one-shots). Revoke the old one with `curl -X DELETE '<old URL>'`.

**`romm-env.age`** (`DB_PASSWD` is certain; **Confirm** the rest: an auth secret
key, `OIDC_CLIENT_ID`/`OIDC_CLIENT_SECRET`, metadata-provider keys). `just secret-edit`, then:

- `DB_PASSWD`: letters and digits only (it is interpolated into SQL). Deploy,
  `sudo systemctl restart postgresql-setup docker-romm`; the setup unit re-applies the role password.
- Auth secret key: `openssl rand -hex 32`; logs everyone out.
- OIDC secret: regenerate in Zitadel as for oauth2-proxy.
- Provider keys: at each provider.

**`grimmory-env.age`**

```bash
printf 'DATABASE_PASSWORD=%s\n' "$(openssl rand -hex 24)" \
  | just secret-write secrets/hosts/homelab/grimmory-env.age force=1
```

Deploy, `sudo systemctl restart mysql docker-grimmory` (the MariaDB post-start
hook re-applies it; every MariaDB client blips).

**`bm-cms-env.age`**: `just secret-edit`. `DATABASE_PASSWORD` and the password
inside `DATABASE_URI` must stay equal. Deploy,
`sudo systemctl restart postgresql-setup docker-bm-cms`. **Confirm** the other
lines; a CMS signing secret would log users out and may void API keys, and a
deploy-hook URL is a credential rolled at its host. Customer-facing: pick a quiet moment.

**`bm-preview-env.age`**

```bash
printf 'PREVIEW_SECRET=%s\n' "$(openssl rand -hex 32)" \
  | just secret-write secrets/hosts/homelab/bm-preview-env.age force=1
```

Deploy, `sudo systemctl restart docker-bm-preview docker-bm-cms` (both read it).

**`bm-preview-htpasswd.age`**

```bash
nix shell nixpkgs#apacheHttpd -c htpasswd -nB <customer user> \
  | just secret-write secrets/hosts/homelab/bm-preview-htpasswd.age force=1
```

Deploy; nginx reads the file per request. Give the customer the new password out of band.

**`navidrome-env.age`**: **Confirm** contents (`just decrypt … | cut -d= -f1`).
External API credentials roll at their provider; a password-encryption key
would be stateful. Deploy, `sudo systemctl restart navidrome`.

**`mosquitto-zigbee2mqtt.age`** and the `password` key of **`zigbee2mqtt-secret.yaml.age`** hold the same value:

```bash
new=$(openssl rand -hex 24)
printf '%s' "$new" | just secret-write secrets/hosts/homelab/mosquitto-zigbee2mqtt.age force=1
just secret-edit secrets/hosts/homelab/zigbee2mqtt-secret.yaml.age     # set password: to the same value
unset new
```

Deploy, `sudo systemctl restart mosquitto zigbee2mqtt`. The broker listens on loopback only.

**`mosquitto-ha.age`**: write a new random value the same way, deploy,
`sudo systemctl restart mosquitto`, then in Home Assistant: Settings, Devices &
services, MQTT, Reconfigure, enter it. HA's MQTT is down in between.

**`zigbee2mqtt-secret.yaml.age`**, other keys: `frontend_token` is any random
string (restart `zigbee2mqtt`, re-enter it in the browser). `network_key`
means re-pairing every device, and the module notes an older plaintext key is
already in git history; exploiting it needs radio range. A decision, not a routine roll.

**`hass.yaml.age`** holds the home's coordinates. A disclosure; nothing to
revoke. **Confirm** it holds no credential.

### 6.3 Obsidian LiveSync

**Device passwords** (`secrets/obsidian/<device>.age`)

```bash
just secret-rotate secrets/obsidian/<device>.age
```

1. Deploy homelab, `sudo systemctl restart couchdb-obsidian-provision` (it resets a changed password).
2. Deploy the device.
3. On the device, Obsidian closed, per vault: delete
   `<vault>/.obsidian/plugins/obsidian-livesync/data.json`, run `obsidian-livesync-seed`.
   Or change the password in the plugin's settings.
4. Phone: `just decrypt secrets/obsidian/phone.age`, enter it in the plugin.

The device cannot sync between steps 1 and 3. `minilab.age` has no device-side
reader (minilab has no desktop): **Confirm** it is still wanted; otherwise
delete the file and its `_users` document.

**`obsidian/passphrase.age`** encrypts vault content end to end. Rolling it
means re-encrypting the remote: set the new passphrase on one device and
rebuild the remote from it, then have every other device (and the phone) fetch
from the remote with the new passphrase; finally store it with
`just secret-write secrets/obsidian/passphrase.age force=1`. `secret-rotate`
refuses it: it declares no `generate`, because a new value in the file changes
no device. It only matters to someone holding the CouchDB data, so it follows
the admin and device passwords.

### 6.4 AI and API keys (home-manager, group **agents**)

Same steps for `anthropic-api-key`, `exa-api-key`, `opencode-go-api-key`,
`command-code-api-key`, `kimi-coding-api-key`, `tensorx-api-key`, `typesafe-api-key`:

1. Create a second key in the provider's dashboard.
2. `wl-paste -n | just secret-write secrets/<name>.age force=1`
3. Deploy each host in the group (all seven for a full roll).
4. Verify with one `pi` request on that provider, or `ai-usage` for the two it reads.
5. Delete the old key at the provider.

Both keys are valid in between. All manual: none of these is known to offer key minting by API.

- **`anthropic-console-session.age`**: log out of the Console (voids the
  cookie), log in, copy the `sessionKey` cookie, write, deploy. It expires
  about monthly regardless.
- **`phoenix-client-key.age`**: Phoenix UI, Settings, API keys, create a system
  key; write; deploy the group; delete the old key. Must be redone whenever `PHOENIX_SECRET` rolls.
- **`grafana-homelab-env.age`**: in the Grafana stack, the service account's
  page, add a token; replace the token line with `just secret-edit`; deploy;
  delete the old token. API: `POST /api/serviceaccounts/<id>/tokens`, then
  `DELETE /api/serviceaccounts/<id>/tokens/<tokenId>`, with an admin token.
- **`spotify-player.age`**: Spotify account page, sign out everywhere, then:

  ```bash
  d=$(mktemp -d)
  spotify_player --cache-folder "$d" authenticate
  just secret-write secrets/spotify-player.age force=1 < "$d/credentials.json"
  rm -rf "$d"
  ```

  Deploy desktop, laptop, work.

- **`turbo-signature-key.age`**: `openssl rand -hex 32`, set it as the Actions
  secret the agents repo's workflow reads (**Confirm** its name) with
  `gh secret set <NAME> -R nickolaj-jepsen/agents`, write the same value here,
  deploy dev hosts. Cache entries signed with the old key become silent misses.
  This personal key also lands on dev-ao, a box where others have root.

### 6.5 Work-owned

These sat in a public repo as ciphertext; their owner decides how they are
rolled and may need to be told.

- **`scaleway/config.age`**: one IAM API key shared by both profiles, with
  production write access. If your IAM user may manage its own keys:

  ```bash
  scw iam api-key create user-id=<your IAM user> description="cli $(date +%F)"
  just secret-edit secrets/scaleway/config.age        # both profiles
  # deploy workdev hosts, then: scw account project list && scw -p ao-prod account project list
  scw iam api-key delete <old access key>
  ```

  Highest-impact item in this section; do it first.

- **`ssh-key-ao.age`**: a key shared with others. Its administrator issues a
  replacement and removes the old public key from AO hosts. Then
  `just secret-write secrets/ssh-key-ao.age force=1 < <new key file>`, deploy
  the six hosts, `ssh-add -D; systemctl --user restart add-ssh-keys`.
- **`k8s/ao-dev.age`, `k8s/ao-prod.age`**: **Confirm** how they authenticate. If
  they carry a cluster admin token (Scaleway Kapsule:
  `scw k8s cluster reset-admin-token <cluster>`, then
  `scw k8s kubeconfig get <cluster> | just secret-write secrets/k8s/ao-dev.age force=1`),
  the reset cuts off everyone using that token: coordinate it.
- **`grafana-mcp-env.age`**: a token on work's Grafana; whoever administers it
  issues a new one and deletes the old. `just secret-edit`, deploy desktop, dev-ao, macbook, work.
- The `URL_*` lines in `glance-env.age` are work hostnames: a disclosure to report, not roll.

### 6.6 Undeclared

No module reads these. Decide, then delete or declare.

- **`kagi-api-key.age`**: if unused, revoke the key at Kagi and `git rm` the file.
- **`hosts/desktop/generated/paseo-env.age`**: purpose unknown. **Confirm**, roll whatever it holds at its issuer, then remove it.
- **`yubikey-identity.age`**: passphrase-encrypted, purpose unknown. **Confirm** what it protects; if it relates to the old YubiKey identity it retires with that identity.

## 7. Automation candidates

Ranked by how much manual work each removes.

1. **Restart on change, for the rest.** `age.secrets.<name>.restartServices`
   exists and covers the single-reader services (section 3). Still manual: the
   container and database pairs (`romm-env`, `grimmory-env`, `bm-cms-env`,
   `bm-preview-env`), where the new password must reach the database role before
   the container restarts. Each needs its setup unit read before it is listed.
2. **One value per file, with `generate`.** In-house randoms that today share a
   file with something else, or lack a template: `grimmory-env`
   (`DATABASE_PASSWORD={password}`), `bm-preview-env`, `mosquitto-ha`,
   `mosquitto-zigbee2mqtt`, the DB passwords in `romm-env` and `bm-cms-env`
   (build `DATABASE_URI` from the parts), the oauth2-proxy cookie secret (its
   own env file), Zigbee2MQTT's `frontend_token` and `password`, RomM's auth
   secret. Then `just secret-rotate` over that list is one loop.
3. **Single source for duplicated values.** Feed Zigbee2MQTT's `password` from
   the mosquitto file instead of a second copy.
4. **Attic end to end.** Rotate the token secret, restart, mint the CI token,
   `gh secret set ATTIC_TOKEN`: every step has a CLI.
5. **Declared arr API keys.** Set `SONARR__AUTH__APIKEY` / `RADARR__AUTH__APIKEY`
   from a generated secret through the services' environment files (check the
   option on the pinned nixpkgs); recyclarr reads the same file. Removes the UI step for the key itself.
6. **Zitadel client secrets.** A service-user token as a secret, then
   `_generate_client_secret`, write, restart, for oauth2-proxy and RomM.
7. **Cloud keys with mint and revoke:** Scaleway (`scw iam api-key`), Backblaze
   (`b2 key`), Grafana service-account and access-policy tokens, Tailscale OAuth
   clients (needs a bootstrap credential kept outside this repo's blast radius).
8. **Login password fan-out.** Apply the hash with `chpasswd -e` at activation,
   or set `users.mutableUsers = false`, so the file is authoritative.
9. **SSH roll helper.** Generate, write the `.pub`, `gh ssh-key add`, and print the hosts still to switch.

Stays manual: GitHub personal tokens, the AI provider keys, the Console
cookie, Spotify, creating a Discord webhook, anything work-owned, the Zigbee
network key, the Zitadel master key, the LiveSync passphrase.

## 8. Full-roll checklist

Trust roots

- [ ] New YubiKey hybrid identity and new backup key in `secrets/masters/`; backup private half in Bitwarden, tested once
- [ ] `just host-enrol` for every host; `just secret-rekey`; every host switched
- [ ] `just secret-status` shows nothing stale; old master identities removed

SSH (section 4)

- [ ] User key rolled on desktop, desktop-wsl, homelab, laptop, macbook, minilab, work
- [ ] Every host switched after each `.pub` change
- [ ] Old keys removed from GitHub and nixbuild.net
- [ ] sshd host key regenerated on each host; clients' `known_hosts` refreshed
- [ ] dev-ao box key: confirmed whether it was in git; rolled if so

Infrastructure access

- [ ] `scaleway/config.age`
- [ ] `ssh-key-ao.age` (owner contacted)
- [ ] `k8s/ao-dev.age`, `k8s/ao-prod.age` (owner contacted)
- [ ] `grafana-mcp-env.age` (owner contacted)
- [ ] `atticd-env.age`; CI token and local logins re-issued
- [ ] `oauth2-proxy-keyfile.age`: client secret and cookie secret
- [ ] `tailscale-authkey.age`; machine list reviewed
- [ ] `restic-env.age`
- [ ] `restic-password.age`
- [ ] `ghcr-pull-token.age`
- [ ] `glance-env.age`: GitHub token, Linear key
- [ ] `hashed-user-password.age`; hash applied on every NixOS host
- [ ] `luks-password.age`; `luksChangeKey` on desktop, laptop, minilab, work

Internet-facing services

- [ ] `couchdb-admin.age`
- [ ] `obsidian/desktop.age`, `laptop.age`, `macbook.age`, `work.age`, `phone.age`; `minilab.age` kept or removed
- [ ] `phoenix-env.age`, then `phoenix-client-key.age`
- [ ] `sonarr-api-key.age`, `radarr-api-key.age`; dependent apps updated
- [ ] `bm-preview-htpasswd.age`; customer informed
- [ ] `bm-cms-env.age`
- [ ] `bm-preview-env.age`
- [ ] `romm-env.age`: DB password, auth secret, OIDC secret, provider keys

Internal services

- [ ] `grimmory-env.age`
- [ ] `mosquitto-zigbee2mqtt.age` + `zigbee2mqtt-secret.yaml.age` `password`
- [ ] `mosquitto-ha.age`; HA reconfigured
- [ ] `zigbee2mqtt-secret.yaml.age` `frontend_token`
- [ ] `navidrome-env.age` (contents confirmed)
- [ ] `grafana-cloud-env.age`
- [ ] `discord-webhook-sys-info.age`

API keys

- [ ] `anthropic-api-key.age`
- [ ] `anthropic-console-session.age`
- [ ] `exa-api-key.age`
- [ ] `opencode-go-api-key.age`
- [ ] `command-code-api-key.age`
- [ ] `kimi-coding-api-key.age`
- [ ] `tensorx-api-key.age`
- [ ] `typesafe-api-key.age`
- [ ] `grafana-homelab-env.age`
- [ ] `spotify-player.age`
- [ ] `turbo-signature-key.age`; CI secret updated

Decisions, not routine rolls

- [ ] `zitadel-master.age`: keep or rebuild
- [ ] `zigbee2mqtt-secret.yaml.age` `network_key`: keep or re-pair
- [ ] `obsidian/passphrase.age`: rebuild the remote or keep
- [ ] restic repository: new repository or keep (with the backup redesign)

Disclosures to note, nothing to roll

- [ ] `hosts-private.age`, `tunnel-home.age`, `hass.yaml.age`, the location and `URL_*` lines of `glance-env.age`

Undeclared

- [ ] `kagi-api-key.age`, `hosts/desktop/generated/paseo-env.age`, `yubikey-identity.age`: purpose confirmed; removed or declared

Afterwards

- [ ] Old keys and tokens revoked at every issuer, not just replaced
- [ ] `just secret-status` clean; `secrets/manifest.json` committed
