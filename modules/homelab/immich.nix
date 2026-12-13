{
  fpLib,
  inputs,
  ...
}: {
  flake.modules.nixos.immich = {
    config,
    lib,
    pkgs,
    ...
  }: let
    domain = "immich.${config.fireproof.homelab.domain}";
    port = 2283;
  in {
    config = lib.mkIf config.fireproof.homelab.enable {
      services.restic.backups.homelab.paths = ["/var/lib/immich"];

      fireproof.homelab.exposure.publicVhosts."${domain}" = "the mobile app backs up through it; Immich's own login";
      services.nginx.virtualHosts."${domain}" = fpLib.mkVirtualHost {
        inherit port;
        websockets = true;
        extraConfig = ''
          client_max_body_size 50000M;
          proxy_read_timeout 600s;
          send_timeout 600s;
        '';
      };

      # Immich logs nothing for a failed login, so they are read from nginx.
      services.fail2ban.jails.immich-login = {
        filter.Definition.failregex = ''^<HOST> \S+ \S+ \[[^]]*\] "POST /api/auth/login\S* HTTP/[^"]+" 401 .* "${lib.escapeRegex domain}"$'';
        settings = {
          enabled = true;
          port = "http,https";
          backend = "auto";
          logpath = "/var/log/nginx/access.log";
        };
      };

      users.users.immich.extraGroups = ["video" "render"];

      services.immich = {
        enable = true;
        package = let
          patchOrjson = import ./_orjson.nix {
            inherit inputs;
            pkgs = pkgs.unstable;
          };
        in
          pkgs.unstable.immich
          // {
            machine-learning = pkgs.unstable.immich.machine-learning.overridePythonAttrs (old: {
              dependencies = patchOrjson old.dependencies;
            });
          };
        host = "127.0.0.1";
        inherit port;
        machine-learning.enable = true;
        accelerationDevices = [
          "/dev/nvidia0"
          "/dev/nvidiactl"
          "/dev/nvidia-uvm"
          "/dev/nvidia-uvm-tools"
          "/dev/nvidia-modeset"
        ];
      };

      systemd.services.immich-server.environment = {
        LIBVA_DRIVER_NAME = "nvidia";
        NVD_BACKEND = "direct";
      };
    };
  };
}
