# Rebuilding the homelab

For when its system disks are gone. Everything comes from this repo and the
restic repository `b2:fireproof-backup`. The commands were checked against the
configuration and the live machine on 2026-12-21, but the whole has never been
run. Loading the database dumps into empty servers is tested every week by
`media-restore-verify`.

A second restic repository, written on Saturdays, is on the first data disk:
`/mnt/data-disk/1/restic`. If that disk survived, it restores faster than B2 but is
up to a week older. Everywhere below, `restic-local` then takes the place of
`restic-homelab`.

## What comes back

- **In restic, nightly:** every service's state and database dumps, Immich and
  Nextcloud files (`just eval services.restic.backups.homelab.paths homelab`).
- **Not backed up:** `/mnt/data` (films, series, music, books, ROMs). It is on
  the two 12 TB disks, which an install does not touch. Losing one loses the
  files on it; there is no parity.
- **Down with the homelab:** SSO, the attic cache (builds fall back to the public
  caches and compiling), Home Assistant. Passkeys and the master backup key are
  in hosted Bitwarden, which is not affected.

You need the YubiKey, or the master backup key from Bitwarden, and a machine
with this repo.

## 1. Install

1. Put in the disks. If the system disks changed, set their new
   `/dev/disk/by-id` names in `hosts/homelab/disk-configuration.nix`. **Those two disks are
   formatted.** The names under `/mnt/data-disk` must stay as they are.
2. Boot any Linux with root SSH (the installer image, for example), then:

   ```bash
   just deploy-remote homelab root@<ip>
   ```

   It makes new host keys and rekeys the secrets for them. Commit what it staged.

3. On new hardware also run `just factor homelab <user@target>` and look at
   `hosts/homelab/system.nix`, which is written for its GPU and BIOS boot.
4. If the public address changed, point the DNS records in Cloudflare at it.

## 2. Stop the backup before it runs

At midnight the empty machine would be backed up, and `latest` would mean that
snapshot. Do this first:

```bash
sudo systemctl mask --runtime --now restic-backups-{homelab,local}.timer media-restore-verify.timer
sudo restic-homelab snapshots --host homelab --latest 3   # pick the last good one
snap=<id>
```

`--runtime` ends at a reboot, so mask again after one.

## 3. Restore the files

Stop whatever writes to what is about to be replaced:

```bash
sudo systemctl stop nextcloud-cron.timer arr-health.timer recyclarr.timer 'docker-*.service' \
  atticd tranquil-pds immich-server immich-machine-learning phpfpm-nextcloud kanidm oauth2-proxy \
  jellyfin sonarr radarr lidarr prowlarr bazarr sabnzbd qbittorrent audiobookshelf navidrome shelfmark \
  home-assistant zigbee2mqtt mosquitto knot-rs spindle
sudo restic-homelab restore "$snap" --target / --ownership-by-name
```

By name, because a reinstall can give services other user ids than the snapshot
has. It downloads about 270 GB.

## 4. Load the databases

**PostgreSQL.** The first boot made empty databases that the dump would collide
with, so start from an empty cluster. `postgresql.service` alone starts one
without them; the target adds them, after the dump.

```bash
sudo systemctl stop postgresql.target postgresql.service
sudo mv /var/lib/postgresql/16 /var/lib/postgresql/16.empty
sudo systemctl start postgresql.service
sudo sh -c 'zcat /var/backup/postgresql/all.sql.gz' | sudo -u postgres psql -X -q -d postgres -o /dev/null
sudo systemctl start postgresql.target
```

The only error to expect is `role "postgres" already exists`. The start of the
target sets the service passwords again from the secrets.

**MariaDB** (Grimmory):

```bash
sudo sh -c 'zcat /var/backup/mysql/grimmory.gz' | sudo mysql grimmory
```

**Kanidm:** section 3 of [kanidm-restore.md](kanidm-restore.md), with the newest
file in `/var/lib/kanidm/backups`.

**SQLite apps.** restic leaves out their live databases and carries a copy, so
the restore put these beside the app, not in it. In bash, as the login shell is fish:

```bash
sqlite=$(nix build --no-link --print-out-paths nixpkgs#sqlite.bin)/bin/sqlite3
load() {
  sudo rm -f "$2" "$2-wal" "$2-shm"
  sudo sh -c "'$sqlite' '$2' < '/var/backup/arr/$1.sql'"
  sudo chown --reference="$(dirname "$2")" "$2"
}
load sonarr   /var/lib/sonarr/.config/NzbDrone/sonarr.db
load radarr   /var/lib/radarr/.config/Radarr/radarr.db
load lidarr   /var/lib/lidarr/.config/Lidarr/lidarr.db
load prowlarr /var/lib/private/prowlarr/prowlarr.db
load bazarr   /var/lib/bazarr/db/bazarr.db
load sabnzbd  /var/lib/sabnzbd/admin/history1.db

# Jellyfin
sudo rm -f /var/lib/jellyfin/data/*.db* /var/lib/jellyfin/data/introskipper/*.db*
sudo cp -a /var/backup/jellyfin/. /var/lib/jellyfin/data/

# Home Assistant
sudo rm -f /var/lib/hass/home-assistant_v2.db*
sudo cp -a /var/backup/hass/home-assistant_v2.db /var/lib/hass/home-assistant_v2.db
```

## 5. Start and check

```bash
sudo reboot
systemctl --failed
```

Then look at the Glance dashboard, sign in at `https://idm.<domain>`, and open
Immich, Nextcloud and Home Assistant. The PDS must answer on
`https://pds.fireproof.website/xrpc/_health`.

When it all holds, take a backup by hand. The reboot has already unmasked the timer:

```bash
sudo systemctl start restic-backups-homelab
sudo rm -r /var/lib/postgresql/16.empty
```
