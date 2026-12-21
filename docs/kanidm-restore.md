# Restoring Kanidm

Kanidm's database holds every passkey and TOTP secret. They exist nowhere
else, so a lost database with no backup means enrolling every credential
again. Sections 1 and 2 were run against the live server on 2026-12-14
(Kanidm 1.12.3), restoring into a scratch database. Section 3 has not been
run.

All commands run on homelab, as the `kanidm` user. `cfg` is the live
configuration:

```bash
cfg=/etc/kanidm/server.toml
```

## What is backed up

- Kanidm writes a backup to `/var/lib/kanidm/backups` at 22:00 and keeps
  seven. restic copies that directory to B2 at midnight, and
  `media-restore-verify` restores the newest into a scratch database every week.
- A backup restores only into the Kanidm version that wrote it. After a
  version bump, the older backups need the older package.
- The files are gzip, whatever they are called. `kanidmd database restore`
  picks the format from the name, so a backup must end in `.json.gz`:
  one named `.json` fails with `serde_json error ... line: 1, column: 1`.

## 1. Take a backup now

With the server running, before an upgrade or any risky change:

```bash
sudo -u kanidm kanidmd scripting backup -c $cfg /var/lib/kanidm/backups/manual-$(date +%F).json.gz
```

## 2. Prove a backup restores

Restores into a scratch database and leaves the live one alone.

```bash
tmp=$(sudo -u kanidm mktemp -d /tmp/kanidm-drill.XXXXXX)
sudo -u kanidm kanidmd scripting backup -c $cfg "$tmp/backup.json.gz"

# The live settings, with the database, port and admin socket moved into $tmp.
sudo grep -v '^db_path\|^bindaddress\|^adminbindpath\|^migration_path' $cfg \
  | sudo -u kanidm tee "$tmp/server.toml" >/dev/null
sudo -u kanidm sed -i "1i db_path = \"$tmp/kanidm.db\"\nbindaddress = \"127.0.0.1:18443\"\nadminbindpath = \"$tmp/sock\"" "$tmp/server.toml"

sudo -u kanidm kanidmd database restore -c "$tmp/server.toml" "$tmp/backup.json.gz"   # ends "Restore Success!"
sudo -u kanidm kanidmd database verify -c "$tmp/server.toml"                          # "Verification passed!"
sudo rm -rf "$tmp"
```

## 3. Restore the live server

1. Pick the backup. The newest in `/var/lib/kanidm/backups`, or from restic
   when the disk is gone:

   ```bash
   sudo restic-homelab snapshots --path /var/lib/kanidm/backups
   sudo restic-homelab restore latest --target /tmp/restore --include /var/lib/kanidm/backups
   ```

2. Check the installed package is the version that wrote it
   (`kanidmd version`). If the backup is older, deploy the commit that
   still had that version first.

3. Stop Kanidm, move the broken database aside, restore, start:

   ```bash
   sudo systemctl stop kanidm
   # All three files: a write-ahead log left behind would be replayed into the new database.
   sudo -u kanidm mkdir /var/lib/kanidm/broken
   sudo -u kanidm sh -c 'mv /var/lib/kanidm/kanidm.db* /var/lib/kanidm/broken/'
   sudo -u kanidm kanidmd database restore -c $cfg <backup>.json.gz
   sudo systemctl start kanidm
   ```

   Starting it provisions groups and clients again from the repo, resets
   `admin` and `idm_admin` to their age secrets, and runs `kanidm-settings`.

4. Sign in at `https://idm.<domain>` with the passkey. oauth2-proxy and the
   apps reconnect by themselves: the clients and their secrets come from
   the repo, not from the backup.

## Locked out, database intact

No restore needed. Reset the credential with a one-time link:

```bash
kanidm login -D idm_admin    # password: `just secret show kanidm-idm-admin`, on a machine with the YubiKey
kanidm person credential create-reset-token nickolaj -D idm_admin
```

If `idm_admin` itself does not work, `sudo systemctl restart kanidm` sets
both built-in accounts back to their age secrets.
