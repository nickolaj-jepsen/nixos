{
  flake.modules.nixos.nginx = {
    config,
    lib,
    pkgs,
    ...
  }: let
    cfg = config.fireproof.homelab;
    ssoCookie = lib.escapeRegex config.services.oauth2-proxy.cookie.name;
  in {
    options.fireproof.homelab.internalStatus = {
      port = lib.mkOption {
        type = lib.types.port;
        default = 8070;
        description = "Loopback port for nginx's internal status vhost and its consumers.";
      };
      baseUrl = lib.mkOption {
        type = lib.types.str;
        readOnly = true;
        default = "http://127.0.0.1:${toString config.fireproof.homelab.internalStatus.port}";
        description = "Base URL of the internal status vhost, derived from its port.";
      };
    };

    config = lib.mkIf config.fireproof.homelab.enable {
      networking.firewall.allowedTCPPorts = [80 443];
      fireproof.homelab.exposure.ports = {
        "tcp/80" = "nginx: ACME challenges and the redirect to HTTPS";
        "tcp/443" = "nginx: every vhost is SSO-gated or listed in exposure.publicVhosts";
      };

      services.nginx = {
        enable = true;
        recommendedTlsSettings = true;
        recommendedOptimisation = true;
        recommendedProxySettings = true;
        recommendedGzipSettings = true;
        recommendedBrotliSettings = true;

        # nixpkgs spools proxied responses to /tmp, which is on the SSD mirror here.
        # The log is combined plus the vhost, appended so fail2ban's stock filters still
        # match: one file serves every site, and jails and audits need to tell them apart.
        appendHttpConfig = ''
          proxy_max_temp_file_size 0;
          # Playback URLs can carry tokens, including in Referer. Keep the same
          # fields for fail2ban on both the HTTP redirect and the HTTPS vhost.
          map $server_name $logged_request {
            default $request;
            jellyfin.${cfg.domain} "$request_method $uri $server_protocol";
          }
          map $server_name $logged_referer {
            default $http_referer;
            jellyfin.${cfg.domain} "-";
          }
          log_format vhost '$remote_addr - $remote_user [$time_local] "$logged_request" '
                           '$status $body_bytes_sent "$logged_referer" "$http_user_agent" "$host"';
          access_log /var/log/nginx/access.log vhost;

          # The request's cookies without oauth2-proxy's session: what fpLib.mkVirtualHost
          # passes to an app. First the cookie at the head of the header, then anywhere after.
          map $http_cookie $sso_stripped_cookie {
            default $http_cookie;
            "~^${ssoCookie}=[^;]*(?:;\s*)?(?<sso_rest>.*)$" $sso_rest;
            "~^(?<sso_head>.*?);\s*${ssoCookie}=[^;]*(?<sso_tail>.*)$" $sso_head$sso_tail;
          }
        '';

        # Bare-IP and unknown-name requests would otherwise fall through to the first
        # vhost and get its certificate and backend.
        virtualHosts."_" = {
          default = true;
          rejectSSL = true;
          locations."/".return = "444";
        };

        virtualHosts."status.localhost" = {
          listen = [
            {
              addr = "127.0.0.1";
              port = cfg.internalStatus.port;
            }
          ];
          locations."/metrics" = {
            extraConfig = ''
              stub_status;
              access_log off;
              allow 127.0.0.1;
              allow ::1;
              deny all;
            '';
          };
        };
      };
      security.acme = {
        acceptTerms = true;
        defaults.email = cfg.acmeEmail;
        # Let's Encrypt asks clients to request 384-bit ECDSA (2026-12-03); lego still defaults to P-256.
        defaults.keyType = "ec384";
      };

      # Per-domain TLS expiry gauge, read straight from the ACME certs (no network
      # probe / hairpin-NAT dependency). The Grafana cert-expiry alert is the backstop
      # for a silently-broken renewal. Configured domains only: a removed vhost leaves its
      # cert behind in /var/lib/acme to expire.
      systemd.services.cert-expiry-gauge = {
        description = "Write ACME cert expiry timestamps for node_exporter";
        serviceConfig = {
          Type = "oneshot";
          ExecStart = lib.getExe (pkgs.writeShellApplication {
            name = "cert-expiry-gauge";
            runtimeInputs = [pkgs.openssl pkgs.coreutils];
            text = ''
              dir=/var/lib/node-exporter-textfile
              out="$dir/cert-expiry.prom.tmp"
              : >"$out"
              for cert in ${lib.escapeShellArgs (map (c: "${c.directory}/cert.pem") (lib.attrValues config.security.acme.certs))}; do
                [ -e "$cert" ] || continue
                domain=$(basename "$(dirname "$cert")")
                end=$(openssl x509 -enddate -noout -in "$cert" | cut -d= -f2)
                printf 'homelab_cert_expiry_timestamp_seconds{domain="%s"} %s\n' \
                  "$domain" "$(date -d "$end" +%s)" >>"$out"
              done
              mv "$out" "$dir/cert-expiry.prom"
            '';
          });
        };
      };
      systemd.timers.cert-expiry-gauge = {
        wantedBy = ["timers.target"];
        timerConfig = {
          OnCalendar = "daily";
          Persistent = true;
        };
      };
    };
  };
}
