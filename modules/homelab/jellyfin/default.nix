{fpLib, ...}: {
  flake.modules.nixos.jellyfin = {
    config,
    lib,
    pkgs,
    ...
  }: let
    cfg = config.fireproof.homelab;
    domain = "jellyfin.${cfg.domain}";
    jf = config.services.jellyfin;
    libraries = ["movie" "radarr" "sonarr" "music"];
    plugins = lib.optionals cfg.jellyfinPlugins.enable (import ./_plugins.nix {
      inherit lib pkgs;
      jellyfin = jf.package;
    });
    playback = builtins.toJSON {inherit (jf) hardwareAcceleration transcoding;};
  in {
    config = lib.mkIf cfg.enable {
      # Use the module's dedicated user/group and leave the firewall closed.
      services.jellyfin = {
        enable = true;
        hardwareAcceleration = {
          enable = true;
          type = "nvenc";
          device = "/dev/nvidia0";
        };
        transcoding = {
          enableHardwareEncoding = true;
          # GTX 970: don't enable HEVC Main10 or VP9 decoding.
          hardwareDecodingCodecs = {
            h264 = true;
            vc1 = true;
          };
          enableToneMapping = false;
          throttleTranscoding = true;
          deleteSegments = true;
        };
      };

      # Let systemd take over the existing media-owned trees recursively on first
      # start. A tmpfiles 'd' changing only the top owner would skip that migration.
      systemd.tmpfiles.settings.jellyfinDirs = lib.mkForce {};
      systemd.services.jellyfin = {
        unitConfig.RequiresMountsFor = ["/mnt/data"];
        requires = ["jellyfin-library-access.service"];
        after = ["jellyfin-library-access.service"];
        serviceConfig = {
          StateDirectory = "jellyfin";
          CacheDirectory = "jellyfin";
          StateDirectoryMode = "0700";
          CacheDirectoryMode = "0700";
          TimeoutStartSec = "5min";
          SupplementaryGroups = ["media" "video" "render"];
          # nixpkgs adds only the card; CUDA also needs the control and UVM nodes.
          DeviceAllow = ["/dev/nvidiactl rw" "/dev/nvidia-uvm rw" "/dev/nvidia-uvm-tools rw" "/dev/nvidia-modeset rw"];
          ProtectHome = true;
          ProtectSystem = lib.mkForce "strict";
          # Mask the pool (including future folders) and re-expose only library
          # roots at their original paths: changing paths loses watched state.
          TemporaryFileSystem = ["/mnt/data:ro"];
          BindReadOnlyPaths = map (name: "/mnt/data/${name}") libraries;
          InaccessiblePaths = ["/mnt/data-disk" "-/var/lib/sonarr" "-/var/lib/radarr" "-/var/lib/lidarr" "-/var/lib/bazarr" "-/var/lib/sabnzbd"];
        };
        # nixpkgs either skips existing XML or replaces it wholesale, and doesn't
        # emit EnableSegmentDeletion. Merge instead, preserving dashboard settings.
        preStart = lib.mkForce ''
          mkdir -p config log
          ${lib.getExe pkgs.python3} ${./settings.py} ${lib.escapeShellArg playback}
          ${lib.getExe pkgs.python3} ${./plugins.py} ${lib.escapeShellArgs plugins}
        '';
      };

      # Older imports were 0600. Repair only media-owned library files as their owner.
      systemd.services.jellyfin-library-access = {
        unitConfig.RequiresMountsFor = ["/mnt/data"];
        serviceConfig = {
          Type = "oneshot";
          User = "media";
          Group = "media";
          WorkingDirectory = "/mnt/data";
          TimeoutStartSec = "10min";
        };
        script = ''
          ${lib.getExe pkgs.findutils} ${lib.escapeShellArgs libraries} -user media -group media \
            \( -type f ! -perm -g+r -o -type d ! -perm -g+rx \) -exec chmod g+rX -- {} +
        '';
      };

      fireproof.homelab.exposure.publicVhosts."${domain}" = "TV and mobile clients can't follow the SSO redirect; Jellyfin's own login";
      services.nginx.virtualHosts."${domain}" = fpLib.mkVirtualHost {
        port = 8096;
        websockets = true;
        # ASP.NET routes are case-insensitive. Only the local scraper gets metrics.
        extraLocations."~* ^/metrics(/|$)".return = "404";
        extraConfig = "proxy_buffering off;";
      };

      # nginx always has the client's address, independent of Jellyfin's proxy settings.
      services.fail2ban.jails.jellyfin-login = {
        filter.Definition.failregex = ''^<HOST> \S+ \S+ \[[^]]*\] "POST /(?i:Users/AuthenticateByName)\S* HTTP/[^"]+" 401 .* "${lib.escapeRegex domain}"$'';
        settings = {
          enabled = true;
          port = "http,https";
          backend = "auto";
          logpath = "/var/log/nginx/access.log";
        };
      };

      fireproof.homelab.dashboard.monitors.jellyfin = {
        title = "Jellyfin";
        url = "https://${domain}";
        checkUrl = "https://${domain}/health";
        icon = "sh:jellyfin";
        group = "media";
      };
    };
  };
}
