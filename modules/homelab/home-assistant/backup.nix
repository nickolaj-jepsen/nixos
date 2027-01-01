{
  flake.modules.nixos.home-assistant-backup = {
    config,
    lib,
    pkgs,
    ...
  }: let
    configDir = config.services.home-assistant.configDir;
    backup = "/var/backup/hass";
    db = "home-assistant_v2.db";
  in {
    config = lib.mkIf config.fireproof.homelab.enable {
      # Restore with Home Assistant stopped: copy the snapshot into configDir without old -wal/-shm files.
      services.restic.backups.homelab = {
        paths = [configDir backup];
        # Exclude live WAL-mode DB + sidecars; restic backs up the consistent .backup snapshot instead.
        exclude = [
          "${configDir}/${db}*"
          "${backup}/.tmp-*"
          "${backup}/*.db-*"
        ];
      };

      systemd.tmpfiles.rules = ["d ${backup} 0700 hass hass -"];

      systemd.services.hass-db-backup = {
        description = "Snapshot Home Assistant SQLite database before backup";
        after = ["home-assistant.service"];
        serviceConfig = {
          Type = "oneshot";
          User = "hass";
          Group = "hass";
          UMask = "0077";
          WorkingDirectory = configDir;
          TimeoutStartSec = "10min";
        };
        # Only replace the previous snapshot after verifying the new copy.
        script = ''
          test -s ${db}
          tmp=$(mktemp ${backup}/.tmp-XXXXXXXX)
          trap 'rm -f "$tmp"' EXIT
          ${lib.getExe pkgs.sqlite} -bail -readonly "./${db}" '.timeout 30000' ".backup $tmp"
          if [ "$(${lib.getExe pkgs.sqlite} -bail -readonly "file:$tmp?immutable=1" 'PRAGMA integrity_check(1)')" != ok ]; then
            echo "Home Assistant: SQLite integrity check failed" >&2
            exit 1
          fi
          mv -T "$tmp" "${backup}/${db}"
        '';
      };

      # wants, not requires: a failed dump must not skip the file backup.
      systemd.services.restic-backups-homelab = {
        wants = ["hass-db-backup.service"];
        after = ["hass-db-backup.service"];
      };
    };
  };
}
