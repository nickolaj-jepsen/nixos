{fpLib, ...}: {
  flake.modules.nixos.plex = {
    config,
    lib,
    pkgs,
    ...
  }: let
    cfg = config.fireproof.homelab;
    domain = "plex.${cfg.domain}";
  in {
    config = lib.mkIf (cfg.enable && cfg.plex.enable) {
      systemd.services.plex.unitConfig.RequiresMountsFor = ["/mnt/data"];

      services.nginx.virtualHosts."${domain}" = fpLib.mkVirtualHost {
        port = 32400;
        websockets = true;
      };
      fireproof.homelab.exposure.publicVhosts."${domain}" = "Plex clients authenticate with plex.tv tokens and cannot use the SSO browser flow";
      fireproof.homelab.exposure.ports = {
        "tcp/3005" = "Plex Companion";
        "tcp/8324" = "Plex for Roku";
        "tcp/32400" = "Plex Media Server";
        "tcp/32469" = "Plex DLNA server";
        "udp/1900" = "Plex DLNA/SSDP discovery";
        "udp/5353" = "Plex Bonjour/Avahi discovery";
        "udp/32410" = "Plex GDM network discovery";
        "udp/32412" = "Plex GDM network discovery";
        "udp/32413" = "Plex GDM network discovery";
        "udp/32414" = "Plex GDM network discovery";
      };

      fireproof.homelab.dashboard.monitors.plex = {
        title = "Plex";
        url = "https://${domain}";
        icon = "sh:plex";
        group = "media";
        altStatusCodes = [401];
      };

      services.plex = {
        enable = true;
        package = pkgs.unstable.plex;
        openFirewall = true;
        user = "media";
        group = "media";
      };
    };
  };
}
