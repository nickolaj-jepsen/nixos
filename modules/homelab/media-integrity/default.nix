{
  flake.modules.nixos.media-integrity = {
    config,
    lib,
    pkgs,
    ...
  }: let
    app = pkgs.python3Packages.buildPythonApplication {
      pname = "media-integrity";
      version = "0.1.0";
      pyproject = true;
      src = ./.;
      build-system = [pkgs.python3Packages.setuptools];
      nativeCheckInputs = [pkgs.python3Packages.pytestCheckHook];
      meta.mainProgram = "media-integrity";
    };
    state = "/var/lib/media-integrity";
    textfile = "/var/lib/node-exporter-textfile";
    metrics = "${textfile}/media-integrity.prom";
    asUser = user: "${pkgs.util-linux}/bin/setpriv --reuid=${user} --regid=${user} --clear-groups";
    configFile = pkgs.writeText "media-integrity.json" (builtins.toJSON {
      inherit metrics;
      directories = ["/mnt/data/movie" "/mnt/data/radarr" "/mnt/data/sonarr"];
      arr = lib.genAttrs ["radarr" "sonarr"] (name: "${config.services.${name}.dataDir}/${name}.db");
      jellyfin = "stdin";
      state = "${state}/state.json";
      report = "${state}/report.json";
      ffprobe = lib.getExe' pkgs.ffmpeg-headless "ffprobe";
      ffmpeg = lib.getExe' pkgs.ffmpeg-headless "ffmpeg";
      limits = {
        run_seconds = 1800;
        probe_files = 200;
        probe_seconds = 60;
        deep_files = 4;
        deep_seconds = 60;
        deep_timeout = 300;
        max_files = 50000;
      };
    });
  in {
    config = lib.mkIf config.fireproof.homelab.enable {
      systemd.tmpfiles.rules = ["d ${state} 0700 media media -"];
      systemd.services.media-integrity = {
        description = "Check the video library read-only and publish aggregate integrity gauges";
        unitConfig.RequiresMountsFor = ["/mnt/data"];
        # Query as Jellyfin: the media account only gets video paths, never
        # the user database. Root opens the export file, not any media files.
        script = ''
          set -o pipefail
          out=${metrics}
          status=0
          ${asUser "jellyfin"} ${lib.getExe pkgs.sqlite} -safe -readonly \
            'file:/var/backup/jellyfin/jellyfin.db?immutable=1' \
            "SELECT json_group_array(Path) FROM BaseItems WHERE MediaType='Video' AND Path IS NOT NULL;" \
            | ${asUser "media"} ${lib.getExe app} ${configFile} > "$out.tmp" || status=$?
          if [[ -s $out.tmp ]]; then
            chmod 0644 "$out.tmp"
            mv "$out.tmp" "$out"
          fi
          exit "$status"
        '';
        serviceConfig = {
          Type = "oneshot";
          CapabilityBoundingSet = ["CAP_SETUID" "CAP_SETGID"];
          ProtectSystem = "strict";
          ReadWritePaths = [state textfile];
          UMask = "0077";
          TimeoutStartSec = "40min";
          Nice = 19;
          IOSchedulingClass = "idle";
          CPUQuota = "50%";
          MemoryMax = "1G";
          ProtectHome = true;
          PrivateTmp = true;
          PrivateDevices = true;
          NoNewPrivileges = true;
          ProtectKernelTunables = true;
          ProtectKernelModules = true;
          ProtectControlGroups = true;
          LockPersonality = true;
          RestrictAddressFamilies = ["AF_UNIX"];
          IPAddressDeny = "any";
        };
      };

      # Avoid the midnight backup and 03:00–06:00 Trickplay window.
      systemd.timers.media-integrity = {
        wantedBy = ["timers.target"];
        timerConfig = {
          OnCalendar = "*-*-* 07:30:00";
          RandomizedDelaySec = "30min";
          Persistent = true;
        };
      };
    };
  };
}
