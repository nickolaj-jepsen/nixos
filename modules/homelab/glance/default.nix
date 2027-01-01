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

    # A refused token still answers with JSON, which a list template reads as an empty list.
    # `list` is the path that only a real answer has.
    apiTemplate = source: list: file: ''
      {{ $status := .Response.StatusCode }}
      {{ $message := or (.JSON.String "message") (.JSON.String "errors.0.message") }}
      {{ if ne $status 200 }}
        <p class="color-negative">${source} answered {{ $status }}{{ with $message }}: {{ . }}{{ end }}</p>
      {{ else }}
        {{ if $message }}<p class="color-negative margin-bottom-10">${source}: {{ $message }}</p>{{ end }}
        {{ if or (.JSON.Exists "${list}.0") (and (not $message) (.JSON.Exists "${list}")) }}
          ${builtins.readFile file}
        {{ else if not $message }}
          <p class="color-negative">${source} answered without a list</p>
        {{ end }}
      {{ end }}
    '';

    templates = {
      recent-repos = apiTemplate "GitHub" "@this" ./templates/recent-repos.tpl;
      prs-awaiting-review = apiTemplate "GitHub" "data.search.nodes" ./templates/prs-awaiting-review.tpl;
      my-pull-requests = apiTemplate "GitHub" "data.open.nodes" ./templates/my-pull-requests.tpl;
      linear-overview =
        # A define can't sit inside the if that apiTemplate adds.
        builtins.readFile ./templates/priority-icon.tpl
        + apiTemplate "Linear" "data.viewer.assignedIssues.nodes" ./templates/linear-overview.tpl;
      linear-notifications = apiTemplate "Linear" "data.notifications.nodes" ./templates/linear-notifications.tpl;
      storage-status = builtins.readFile ./templates/storage-status.tpl;
    };

    homePage = import ./_home-page.nix {inherit cfg fpLib lib templates;};
    workPage = import ./_work-page.nix {inherit templates;};
  in {
    options.fireproof.homelab.dashboard.monitors = lib.mkOption {
      type = lib.types.attrsOf (lib.types.submodule {
        options = {
          title = lib.mkOption {type = lib.types.str;};
          url = lib.mkOption {
            type = lib.types.str;
            description = "Link opened from the dashboard; also probed unless checkUrl is set.";
          };
          icon = lib.mkOption {
            type = lib.types.str;
            example = "sh:jellyfin";
          };
          group = lib.mkOption {
            type = lib.types.enum ["home" "media" "downloads" "infra"];
            description = "Dashboard section; the renderer orders sections and sorts by title within each.";
          };
          # SSO-gated sites need a loopback check-url; the public URL only reaches the SSO login.
          checkUrl = lib.mkOption {
            type = lib.types.nullOr lib.types.str;
            default = null;
            description = "URL Glance probes instead of url.";
          };
          altStatusCodes = lib.mkOption {
            type = lib.types.listOf lib.types.int;
            default = [];
            description = "Extra HTTP status codes that count as up.";
          };
        };
      });
      default = {};
      description = "Glance home-page monitor entries, set by each service leaf.";
    };

    config = lib.mkIf config.fireproof.homelab.enable {
      age.secrets.glance-env = {
        file = ./glance-env.age;
        description = "GITHUB_TOKEN, LINEAR_API_KEY, location and work URLs";
        issuer = "GitHub, Linear";
        roll = "manual";
        flags = ["disclosure"];
        restartServices = ["glance"];
      };

      # Grafana Cloud has no leaf here to own its entry.
      fireproof.homelab.dashboard.monitors.grafana = {
        title = "Grafana";
        url = "https://fireproof.grafana.net/d/hl-home/home";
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

      # Glance fetches only while a page load waits for it, so ask before a person does.
      # A tick starts a little over a minute after the last, so a cache of whole minutes has just ended.
      # One process, not a timer: every run of a unit logs lines that go to Loki.
      systemd.services.glance-warm = {
        description = "Keep the Glance pages fetched";
        wantedBy = ["multi-user.target"];
        after = ["glance.service"];
        serviceConfig = {
          ExecStart = lib.getExe (pkgs.writeShellApplication {
            name = "glance-warm";
            runtimeInputs = [pkgs.coreutils pkgs.curl];
            text = ''
              warm() {
                curl -sf -o /dev/null --max-time 50 "http://127.0.0.1:${toString port}/api/pages/$1/content/" || true
              }
              # Apps that are still starting would show as down until the monitor cache ends.
              read -r up _ </proc/uptime
              [ "''${up%.*}" -ge 180 ] || sleep 180
              while true; do
                warm home
                read -r day hour < <(date '+%u %-H')
                if [ "$day" -le 5 ] && [ "$hour" -ge 7 ] && [ "$hour" -lt 17 ]; then
                  warm work
                fi
                sleep 60
              done
            '';
          });
          Restart = "always";
          RestartSec = "30s";
          DynamicUser = true;
          ProtectSystem = "strict";
          ProtectHome = true;
          PrivateDevices = true;
          NoNewPrivileges = true;
          CapabilityBoundingSet = "";
          IPAddressDeny = "any";
          IPAddressAllow = "localhost";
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
