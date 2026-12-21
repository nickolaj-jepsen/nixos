{
  flake.modules.nixos.restic = {
    pkgs,
    config,
    lib,
    ...
  }: {
    config = lib.mkIf config.fireproof.homelab.enable {
      environment.systemPackages = with pkgs; [
        restic
      ];

      # No `generate`: the repository is encrypted with this value, and a new one cannot open it.
      age.secrets.restic-password = {
        file = ./restic-password.age;
        description = "restic repository password";
        issuer = "in-house";
        roll = "scriptable";
        flags = ["stateful"];
      };
      age.secrets.restic-env = {
        file = ./restic-env.age;
        description = "Backblaze B2 application key";
        issuer = "Backblaze";
        roll = "scriptable";
      };

      services.restic.backups.homelab = {
        repository = "b2:fireproof-backup";
        timerConfig = {
          OnCalendar = "daily";
          Persistent = true;
        };
        # Irreplaceable leftovers from the pre-NixOS Docker server (game worlds, own code, SQL dump).
        paths = ["${config.users.users.${config.fireproof.username}.home}/archive"];
        passwordFile = "${config.age.secrets.restic-password.path}";
        environmentFile = "${config.age.secrets.restic-env.path}";
        # Same trap for the parent snapshot: a new path in `paths` would otherwise re-read all 224 GiB.
        extraBackupArgs = ["--group-by host"];
        pruneOpts = [
          # The default host+paths grouping freezes a group whenever `paths` changes: its snapshots never age out.
          "--group-by host"
          "--keep-daily 7"
          "--keep-weekly 5"
          "--keep-monthly 12"
          "--keep-yearly 75"
        ];
        # prune only proves packs exist; reading a sample catches corrupted contents.
        checkOpts = ["--read-data-subset=2%"];
      };

      # "Last successful backup" gauge for node_exporter's textfile collector.
      # ExecStartPost runs only on success, so a stale gauge means a backup that
      # silently didn't run — that's what the BackupStale alert (../alerts) watches.
      systemd.services.restic-backups-homelab.serviceConfig.ExecStartPost = lib.getExe (pkgs.writeShellApplication {
        name = "restic-freshness-gauge";
        runtimeInputs = [pkgs.coreutils];
        text = ''
          dir=/var/lib/node-exporter-textfile
          printf 'homelab_restic_last_success_timestamp_seconds %s\n' "$(date +%s)" >"$dir/restic.prom.tmp"
          mv "$dir/restic.prom.tmp" "$dir/restic.prom"
        '';
      });
    };
  };
}
