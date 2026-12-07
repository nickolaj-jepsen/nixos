{fpLib, ...}: {
  flake.modules.nixos.glance = {
    config,
    lib,
    pkgs,
    ...
  }: let
    c = config.fireproof.theme.colors;
    # Glance wants HSL; derive it from the hex palette so there's one source.
    hsl = builtins.mapAttrs (_: fpLib.hexToHsl) {
      inherit (c) bg accent green red;
    };
    cfg = config.fireproof.homelab;
    domain = "glance.${cfg.domain}";
    port = 8088;

    customCss = pkgs.writeText "glance-custom.css" ''
      :root { --storage-warn: #${c.orange}; }
      ${builtins.readFile ./templates/custom.css}
    '';

    templates = {
      recent-repos = builtins.readFile ./templates/recent-repos.tpl;
      prs-awaiting-review = builtins.readFile ./templates/prs-awaiting-review.tpl;
      my-pull-requests = builtins.readFile ./templates/my-pull-requests.tpl;
      linear-overview = builtins.readFile ./templates/linear-overview.tpl;
      linear-notifications = builtins.readFile ./templates/linear-notifications.tpl;
      storage-status = builtins.readFile ./templates/storage-status.tpl;
    };

    homePage = import ./_home-page.nix {
      inherit cfg lib templates;
      inherit (config) services;
    };
    workPage = import ./_work-page.nix {inherit templates;};
  in {
    config = lib.mkIf config.fireproof.homelab.enable {
      age.secrets.glance-env = {
        file = ../../../secrets/hosts/homelab/glance-env.age;
        description = "GITHUB_TOKEN, LINEAR_API_KEY, location and work URLs";
        issuer = "GitHub, Linear";
        roll = "manual";
        flags = ["disclosure"];
        restartServices = ["glance"];
      };

      # Grafana Cloud has no leaf here to own its entry.
      fireproof.homelab.dashboard.monitors.grafana = {
        title = "Grafana";
        url = "https://fireproof.grafana.net/a/grafana-setupguide-app/home";
        icon = "si:grafana";
        group = "infra";
      };

      services.glance = {
        enable = true;
        environmentFile = config.age.secrets.glance-env.path;
        settings = {
          server = {
            inherit port;
            host = "127.0.0.1";
            base-url = "https://${domain}";
          };
          theme = {
            background-color = hsl.bg;
            primary-color = hsl.accent;
            positive-color = hsl.green;
            negative-color = hsl.red;
            contrast-multiplier = 1.1;
            text-saturation-multiplier = 1.0;
            custom-css-file = "https://${domain}/custom.css";
            disable-picker = true;
          };
          branding = {
            hide-footer = true;
          };
          pages = [homePage workPage];
        };
      };

      services.oauth2-proxy.nginx.virtualHosts."${domain}".allowed_groups = ["default"];

      services.nginx.virtualHosts."${domain}" = fpLib.mkVirtualHost {
        inherit port;
        extraLocations."= /custom.css" = {
          alias = customCss;
          extraConfig = ''
            add_header Content-Type text/css;
          '';
        };
      };
    };
  };
}
