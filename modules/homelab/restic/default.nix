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

      # A second copy in the house, for when B2 or its key is unusable. Not for losing the machine.
      # Straight on one disk, as the mergerfs pool needs both. No smartd long test on Saturdays.
      services.restic.backups.local = {
        inherit (config.services.restic.backups.homelab) paths exclude passwordFile extraBackupArgs;
        repository = "/mnt/data-disk/1/restic";
        initialize = true;
        timerConfig = {
          OnCalendar = "Sat 03:00"; # after the nightly run, whose dumps it reuses
          Persistent = true;
        };
        pruneOpts = [
          "--group-by host"
          "--keep-weekly 5"
          "--keep-monthly 6"
        ];
        checkOpts = ["--read-data-subset=5%"];
      };
      systemd.services.restic-backups-local = {
        # Else `initialize` makes a new repository on the root disk when the mount is missing.
        unitConfig.RequiresMountsFor = ["/mnt/data-disk/1"];
        serviceConfig = {
          Nice = 19;
          IOSchedulingClass = "idle";
        };
      };

      # "Last successful backup" gauge for node_exporter's textfile collector.
      # ExecStartPost runs only on success, so a stale gauge means a backup that
      # silently didn't run — that's what the BackupStale alert (../alerts) watches.
      # restic prints the sizes only in its log, so they are read back from this run's journal.
      systemd.services.restic-backups-homelab.serviceConfig.ExecStartPost = lib.getExe (pkgs.writeShellApplication {
        name = "restic-freshness-gauge";
        runtimeInputs = [pkgs.coreutils pkgs.gawk pkgs.systemd];
        text = ''
          dir=/var/lib/node-exporter-textfile
          {
            printf 'homelab_restic_last_success_timestamp_seconds %s\n' "$(date +%s)"
            journalctl --sync || true
            journalctl _SYSTEMD_INVOCATION_ID="$INVOCATION_ID" -o cat --no-pager | awk '
              function bytes(n, unit) {
                return sprintf("%.0f", n * 1024 ^ (index("BKMGT", substr(unit, 1, 1)) - 1))
              }
              /^Added to the repository: / { print "homelab_restic_added_bytes " bytes($5, $6) }
              /^processed [0-9]+ files, / {
                print "homelab_restic_files " $2
                print "homelab_restic_processed_bytes " bytes($4, $5)
                n = split($7, part, ":"); seconds = 0
                for (i = 1; i <= n; i++) seconds = seconds * 60 + part[i]
                print "homelab_restic_duration_seconds " seconds
              }' || true
          } >"$dir/restic.prom.tmp"
          mv "$dir/restic.prom.tmp" "$dir/restic.prom"
        '';
      });
    };
  };
}
