# Standalone: not a download client of the arrs.
{fpLib, ...}: {
  flake.modules.nixos.qbittorrent = {
    config,
    lib,
    pkgs,
    ...
  }: let
    cfg = config.fireproof.homelab;
    qb = config.services.qbittorrent;
    domain = "qbittorrent.${cfg.domain}";
    port = 8086;
    downloads = "/mnt/data/torrents";
    ns = "qbittorrent";
    nsUnit = "qbittorrent-netns.service";
    wgConf = config.age.secrets."qbittorrent-wg.conf".path;
    resolvConf = "/run/qbittorrent-netns/resolv.conf";
    inNamespace = {
      bindsTo = [nsUnit];
      after = [nsUnit];
      serviceConfig.NetworkNamespacePath = "/run/netns/${ns}";
    };
  in {
    config = lib.mkIf cfg.enable {
      age.secrets."qbittorrent-wg.conf" = {
        file = ./qbittorrent-wg.conf.age;
        description = "Mullvad WireGuard configuration for qBittorrent, the .conf file as downloaded";
        issuer = "Mullvad";
        roll = "manual";
        restartServices = ["qbittorrent-netns"];
      };

      systemd = {
        services = {
          # The kill switch: the namespace holds only lo and the tunnel, so without the tunnel
          # there is no route out. WireGuard's own UDP socket stays in the host's namespace,
          # where the interface is created.
          qbittorrent-netns = {
            description = "Mullvad network namespace for qBittorrent";
            path = [pkgs.iproute2 pkgs.wireguard-tools];
            serviceConfig = {
              Type = "oneshot";
              RemainAfterExit = true;
              RuntimeDirectory = "qbittorrent-netns";
              # Also after a failed start, so the next one begins clean.
              ExecStopPost = [
                "-${pkgs.iproute2}/bin/ip link del wg-qbt"
                "-${pkgs.iproute2}/bin/ip netns del ${ns}"
              ];
            };
            script = ''
              values() { sed -nE "s/^$1[[:space:]]*=[[:space:]]*//p" ${wgConf} | tr ',\r' '  '; }

              ip netns add ${ns}
              ip -n ${ns} link set lo up
              ip link add wg-qbt type wireguard
              ip link set wg-qbt netns ${ns}
              wg-quick strip ${wgConf} | ip netns exec ${ns} wg setconf wg-qbt /dev/stdin
              for address in $(values Address); do
                ip -n ${ns} address add "$address" dev wg-qbt
              done
              ip -n ${ns} link set wg-qbt up
              ip -n ${ns} -4 route add default dev wg-qbt
              if [[ $(values Address) == *:* ]]; then
                ip -n ${ns} -6 route add default dev wg-qbt
              fi
              for server in $(values DNS); do
                echo "nameserver $server"
              done > ${resolvConf}
            '';
          };

          qbittorrent = lib.mkMerge [
            inNamespace
            {
              unitConfig.RequiresMountsFor = ["/mnt/data"];
              serviceConfig = {
                ProtectSystem = lib.mkForce "strict";
                ReadWritePaths = [qb.profileDir downloads];
                # Same user as the arrs, whose state holds API keys.
                InaccessiblePaths = [
                  "-/var/lib/sonarr"
                  "-/var/lib/radarr"
                  "-/var/lib/lidarr"
                  "-/var/lib/bazarr"
                  "-/var/lib/sabnzbd"
                  # Unix sockets cross network namespaces: these would resolve names outside the tunnel.
                  "-/run/nscd"
                  "-/run/systemd/resolve/io.systemd.Resolve"
                ];
                BindReadOnlyPaths = ["${resolvConf}:/etc/resolv.conf"];
                UMask = "0002";
              };
            }
          ];

          # nginx cannot reach into the namespace; the socket below listens on the host's loopback.
          qbittorrent-ui = lib.mkMerge [
            inNamespace
            {
              description = "Proxy to the qBittorrent web UI";
              serviceConfig = {
                ExecStart = "${config.systemd.package}/lib/systemd/systemd-socket-proxyd 127.0.0.1:${toString port}";
                DynamicUser = true;
              };
            }
          ];
        };
        sockets.qbittorrent-ui = {
          wantedBy = ["sockets.target"];
          listenStreams = ["127.0.0.1:${toString port}"];
        };
        tmpfiles.rules = ["d ${downloads} 0775 media media -"];
      };

      services = {
        qbittorrent = {
          enable = true;
          user = "media";
          group = "media";
          webuiPort = port;
          # Rewritten on every start: settings changed in the web UI last until then.
          serverConfig = {
            LegalNotice.Accepted = true;
            BitTorrent.Session.DefaultSavePath = downloads;
            Preferences.WebUI = {
              Address = "127.0.0.1";
              # Every request arrives through the proxy, from loopback: the SSO gate is the login.
              LocalHostAuth = false;
            };
          };
        };

        restic.backups.homelab.paths = [qb.profileDir];
        nginx.virtualHosts."${domain}" = fpLib.mkVirtualHost {inherit port;};
        oauth2-proxy.nginx.virtualHosts."${domain}".allowed_groups = ["arr"];
      };

      fireproof.homelab.dashboard.monitors.qbittorrent = {
        title = "qBittorrent";
        url = "https://${domain}";
        checkUrl = "http://127.0.0.1:${toString port}";
        icon = "sh:qbittorrent";
        group = "downloads";
      };
    };
  };
}
