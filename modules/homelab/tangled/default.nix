# Tangled (tangled.org): a knot hosts the git repositories and a spindle runs their CI.
# Both are registered on tangled.org by their hostname, which is also their did:web
# identity, so the hostnames must never change.
{
  fpLib,
  inputs,
  ...
}: {
  flake.homelabModules.tangled = {
    config,
    lib,
    pkgs,
    ...
  }: let
    cfg = config.fireproof.homelab;
    knotDomain = "knot.${cfg.domain}";
    spindleDomain = "spindle.${cfg.domain}";
    knotPort = 5555;
    spindlePort = 6555;
    knotState = config.services.tangled.knot-rs.stateDir;
  in {
    imports = [
      inputs.tangled.nixosModules.knot-rs
      inputs.tangled.nixosModules.spindle
    ];

    config = lib.mkMerge [
      (lib.mkIf (cfg.enable && cfg.tangled.enable) {
        age.secrets.knot-env = {
          file = ./knot-env.age;
          description = "Tangled knot KNOT_MASTER_KEY, which unseals its signing key";
          issuer = "in-house (openssl rand -base64 32)";
          roll = "auto";
          # A new key cannot open the existing sealed-keys file.
          flags = ["stateful"];
          restartServices = ["knot-rs"];
          # root reads EnvironmentFile before dropping to the knot user, so root:root 0400 works.
        };

        services.tangled.knot-rs = {
          enable = true;
          environmentFile = config.age.secrets.knot-env.path;
          settings = {
            server = {
              hostname = knotDomain;
              admins = [cfg.tangled.owner];
              listen_addr = "127.0.0.1:${toString knotPort}";
              # Not 22: sshd keeps it. Clients need `Port 2222` for this host.
              ssh_listen_addr = "[::]:2222";
            };
            atproto.plc_directory = "https://plc.directory";
            contact.email = cfg.acmeEmail;
            # nginx sets X-Forwarded-For; rate limits then key on the client, not on nginx.
            xrpc = {
              trusted_proxy_header = "x-forwarded-for";
              trusted_proxies = ["127.0.0.1" "::1"];
            };
          };
        };

        fireproof.homelab.exposure.ports."tcp/2222" = "Tangled knot: git over SSH. Its own server, keys read from each user's PDS; no shell";
        fireproof.homelab.exposure.publicVhosts.${knotDomain} = "Tangled knot: tangled.org and git clients call its XRPC and serve its did:web; it authenticates writes itself";
        services.nginx.virtualHosts.${knotDomain} = fpLib.mkVirtualHost {
          port = knotPort;
          websockets = true;
          # Pushes and LFS objects stream instead of spooling to /tmp; event subscriptions stay open.
          extraConfig = ''
            client_max_body_size 0;
            proxy_request_buffering off;
            proxy_buffering off;
            proxy_read_timeout 1h;
          '';
        };

        fireproof.homelab.dashboard.monitors.tangled-knot = {
          title = "Tangled knot";
          url = "https://${knotDomain}/xrpc/_health";
          icon = "mdi:source-branch";
          group = "infra";
        };

        # repos, LFS, the sealed signing key and the ssh host key.
        services.restic.backups.homelab.paths = [knotState];
      })

      (lib.mkIf (cfg.enable && cfg.tangled.spindle.enable) {
        age.secrets.spindle-key = {
          file = ./spindle-key.age;
          description = "Tangled spindle EC P-256 signing key, published in its did:web document";
          issuer = "in-house (openssl ecparam -name prime256v1 -genkey -noout)";
          roll = "auto";
          # Others keep trusting the old key from the DID document for a while after a change.
          flags = ["stateful"];
          restartServices = ["spindle"];
          # The spindle runs as root.
        };

        services.tangled.spindle = {
          enable = true;
          server = {
            hostname = spindleDomain;
            owner = cfg.tangled.owner;
            # The module default is 0.0.0.0; nginx is the only way in.
            listenAddr = "127.0.0.1:${toString spindlePort}";
          };
          keyPath = config.age.secrets.spindle-key.path;
          contact.email = cfg.acmeEmail;
          # Keep run logs on disk instead of the module's default S3 bucket.
          artifactStores.s3.bucket = "";
        };

        # Workflows pick a microVM image by name (`image: nixos`).
        systemd.tmpfiles.rules = [
          "L+ ${config.services.tangled.spindle.pipelines.microvm.imageDir}/nixos - - - - ${inputs.tangled.packages.${pkgs.stdenv.hostPlatform.system}.spindle-nixos-image}"
        ];

        fireproof.homelab.exposure.publicVhosts.${spindleDomain} = "Tangled spindle: tangled.org reads pipeline status and logs over XRPC; only the owner's repos run (admission closed)";
        services.nginx.virtualHosts.${spindleDomain} = fpLib.mkVirtualHost {
          port = spindlePort;
          websockets = true;
          # Logs stream over a websocket for the whole run.
          extraConfig = ''
            proxy_buffering off;
            proxy_read_timeout 1h;
          '';
        };

        fireproof.homelab.dashboard.monitors.tangled-spindle = {
          title = "Tangled spindle";
          url = "https://${spindleDomain}/_health";
          icon = "mdi:cog-sync";
          group = "infra";
        };
      })
    ];
  };
}
