{
  flake.modules.nixos.jellyfin-backup = {
    config,
    lib,
    pkgs,
    ...
  }: let
    jf = config.services.jellyfin;
    backup = "/var/backup/jellyfin";
    # Jellyfin and Playback Reporting use data/; Intro Skipper has its own subdirectory.
    databases = ["*.db" "introskipper/*.db"];
  in {
    config = lib.mkIf config.fireproof.homelab.enable {
      # Restore with Jellyfin stopped: copy the snapshots into data/ without old -wal/-shm files.
      services.restic.backups.homelab = {
        paths = [jf.dataDir backup];
        # Reading a snapshot with ordinary SQLite clients can leave stale
        # sidecars. Restore only the self-contained files produced by .backup.
        exclude = [jf.logDir "${backup}/.tmp-*" "${backup}/**/*.db-*" "${backup}/*.db-*"] ++ map (db: "${jf.dataDir}/data/${db}*") databases;
      };
      systemd.tmpfiles.rules = ["d ${backup} 0700 ${jf.user} ${jf.group} -"];
      systemd.services.jellyfin-db-backup = {
        after = ["jellyfin.service"];
        serviceConfig = {
          Type = "oneshot";
          User = jf.user;
          Group = jf.group;
          UMask = "0077";
          WorkingDirectory = "${jf.dataDir}/data";
          TimeoutStartSec = "10min";
        };
        # Only replace the previous snapshot after checking the new copy.
        script = ''
          test -s jellyfin.db
          shopt -s nullglob
          for db in ${lib.concatStringsSep " " databases}; do
            test -s "$db"
            mkdir -p "${backup}/$(dirname "$db")"
            tmp=$(mktemp ${backup}/.tmp-XXXXXXXX)
            trap 'rm -f "$tmp"' EXIT
            ${lib.getExe pkgs.sqlite} -bail -readonly "./$db" '.timeout 30000' ".backup $tmp"
            test "$(${lib.getExe pkgs.sqlite} -bail -readonly "file:$tmp?immutable=1" 'PRAGMA integrity_check(1)')" = ok
            mv -T "$tmp" "${backup}/$db"
          done
        '';
      };
      # As for arr-db-dump, a failure must not prevent the rest of the host being backed up.
      systemd.services.restic-backups-homelab = {
        wants = ["jellyfin-db-backup.service"];
        after = ["jellyfin-db-backup.service"];
      };
    };
  };
}
