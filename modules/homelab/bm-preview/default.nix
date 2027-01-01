# Manual steps before `just switch`:
#   - bm-preview-env.age: PREVIEW_SECRET=<long random string>
#   - bm-preview-htpasswd.age: htpasswd -nB line for the customer
#   - DNS record: preview.bmtomrermontage.dk -> this host
#   - Pin _image.nix from the bm-website CI `preview-image` job summary
{fpLib, ...}: {
  flake.modules.nixos.bm-preview = {
    config,
    lib,
    pkgs,
    ...
  }: let
    # https://www.cloudflare.com/ips-v4 and ips-v6, read 2026-12-05.
    cloudflareRanges = [
      "173.245.48.0/20"
      "103.21.244.0/22"
      "103.22.200.0/22"
      "103.31.4.0/22"
      "141.101.64.0/18"
      "108.162.192.0/18"
      "190.93.240.0/20"
      "188.114.96.0/20"
      "197.234.240.0/22"
      "198.41.128.0/17"
      "162.158.0.0/15"
      "104.16.0.0/13"
      "104.24.0.0/14"
      "172.64.0.0/13"
      "131.0.72.0/22"
      "2400:cb00::/32"
      "2606:4700::/32"
      "2803:f800::/32"
      "2405:b500::/32"
      "2405:8100::/32"
      "2a06:98c0::/29"
      "2c0f:f248::/32"
    ];
    domain = "preview.bmtomrermontage.dk";
    port = 4321;
    network = "bm";
  in {
    config = lib.mkIf config.fireproof.homelab.enable {
      age.secrets.bm-preview-env = {
        file = ./bm-preview-env.age;
        description = "bm-preview's PREVIEW_SECRET";
        issuer = "in-house";
        roll = "auto";
      };
      age.secrets.bm-preview-htpasswd = {
        file = ./bm-preview-htpasswd.age;
        description = "The customer's basic-auth line for bm-preview";
        issuer = "in-house";
        roll = "manual";
        flags = ["shared"];
        owner = "nginx";
      };

      # Named network: default docker bridge has no DNS for container names.
      systemd.services.docker-network-bm = {
        after = ["docker.service"];
        requires = ["docker.service"];
        wantedBy = ["multi-user.target"];
        serviceConfig = {
          Type = "oneshot";
          RemainAfterExit = true;
        };
        script = ''
          ${pkgs.docker}/bin/docker network inspect ${network} >/dev/null 2>&1 \
            || ${pkgs.docker}/bin/docker network create ${network}
        '';
      };

      virtualisation.oci-containers.containers.bm-preview = {
        image = import ./_image.nix;
        login = {
          registry = "ghcr.io";
          username = "nickolaj-jepsen";
          passwordFile = config.age.secrets.ghcr-pull-token.path;
        };
        environment.CMS_URL = "http://bm-cms:3000";
        environmentFiles = [config.age.secrets.bm-preview-env.path];
        ports = ["127.0.0.1:${toString port}:8080"];
        extraOptions = ["--network=${network}" "--cap-drop=ALL" "--security-opt=no-new-privileges"];
      };

      virtualisation.oci-containers.containers.bm-cms = {
        environment.PREVIEW_URL = "https://${domain}";
        environmentFiles = [config.age.secrets.bm-preview-env.path];
        extraOptions = ["--network=${network}"];
      };

      systemd.services.docker-bm-preview = {
        after = ["docker-network-bm.service"];
        requires = ["docker-network-bm.service"];
        serviceConfig = {
          Restart = lib.mkForce "always";
          RestartSec = "15s";
          MemoryMax = "512M";
        };
      };
      systemd.services.docker-bm-cms = {
        after = ["docker-network-bm.service"];
        requires = ["docker-network-bm.service"];
      };

      fireproof.homelab.exposure.publicVhosts."${domain}" = "the customer's preview site, behind HTTP basic auth";
      services.nginx.virtualHosts."${domain}" =
        fpLib.mkVirtualHost {inherit port;}
        // {
          basicAuthFile = config.age.secrets.bm-preview-htpasswd.path;
          # This vhost is proxied by Cloudflare: without the visitor's address the log, and
          # so fail2ban, would see Cloudflare's edges as the client.
          extraConfig = ''
            add_header X-Robots-Tag "noindex, nofollow" always;
            real_ip_header CF-Connecting-IP;
            ${lib.concatMapStrings (range: "set_real_ip_from ${range};\n") cloudflareRanges}
          '';
        };
    };
  };
}
