{
  cfg,
  fpLib,
  lib,
  templates,
}: let
  # The tiles on the first screen, in order: names from fireproof.homelab.dashboard.monitors.
  pinned = ["jellyfin" "immich" "radarr" "nextcloud" "grimmory" "home-assistant" "sonarr" "phoenix"];
  groupOrder = ["home" "media" "downloads" "infra"];
  toSite = m:
    {
      inherit (m) title url icon;
      same-tab = true;
    }
    // lib.optionalAttrs (m.checkUrl != null) {check-url = m.checkUrl;}
    // lib.optionalAttrs (m.altStatusCodes != []) {alt-status-codes = m.altStatusCodes;};
  pinnedSites = map (name: toSite cfg.dashboard.monitors.${name}) pinned;
  otherSites = lib.concatMap (group:
    map toSite (lib.sort (a: b: lib.toLower a.title < lib.toLower b.title)
      (lib.filter (m: m.group == group) (lib.attrValues (removeAttrs cfg.dashboard.monitors pinned)))))
  groupOrder;
in {
  name = "Home";
  columns = [
    {
      size = "small";
      widgets = [
        {
          type = "weather";
          title = "Weather";
          location = "\${WEATHER_LOCATION}";
          units = "metric";
          hour-format = "24h";
        }
        {
          type = "custom-api";
          title = "Storage";
          title-url = "https://fireproof.grafana.net/d/hl-storage/storage";
          cache = "50s";
          # Written by storage-status.service.
          url = "${cfg.internalStatus.baseUrl}/storage.json";
          template = templates.storage-status;
        }
        {
          type = "bookmarks";
          title = "Links";
          css-class = "compact-links";
          groups = [
            {
              title = "Social";
              links = [
                {
                  title = "Gmail";
                  url = "https://mail.google.com";
                  icon = "si:gmail";
                  same-tab = true;
                }
                {
                  title = "Reddit";
                  url = "https://old.reddit.com";
                  icon = "si:reddit";
                  same-tab = true;
                }
                {
                  title = "Github";
                  url = "https://github.com";
                  icon = "si:github";
                  same-tab = true;
                }
              ];
            }
            {
              title = "NixOS";
              links = [
                {
                  title = "NixOS Search";
                  url = "https://search.nixos.org";
                  icon = "si:nixos";
                  same-tab = true;
                }
                {
                  title = "Home-manager Search";
                  url = "https://home-manager-options.extranix.com";
                  icon = "mdi:home";
                  same-tab = true;
                }
                {
                  title = "Noogle";
                  url = "https://noogle.dev";
                  icon = "mdi:text-search";
                  same-tab = true;
                }
              ];
            }
            {
              title = "Streaming";
              links = [
                {
                  title = "YouTube";
                  url = "https://youtube.com";
                  icon = "si:youtube";
                  same-tab = true;
                }
                {
                  title = "Twitch";
                  url = "https://twitch.tv";
                  icon = "si:twitch";
                  same-tab = true;
                }
                {
                  title = "DR TV";
                  url = "https://dr.dk/tv";
                  icon = "mdi:television";
                  same-tab = true;
                }
              ];
            }
            {
              title = "Account";
              links = [
                {
                  # Kanidm has no logout endpoint an app can call: oauth2-proxy drops its
                  # own session, then sends the browser on to Kanidm's logout page.
                  title = "Sign out";
                  url = "https://oauth2-proxy.${cfg.domain}/oauth2/sign_out?rd=${lib.escapeURL "${(fpLib.kanidm cfg.domain).origin}/ui/logout"}";
                  icon = "mdi:logout";
                  same-tab = true;
                }
              ];
            }
          ];
        }
      ];
    }
    {
      size = "full";
      widgets = [
        {
          type = "monitor";
          title = "Applications";
          css-class = "pinned-apps";
          cache = "290s";
          sites = pinnedSites;
        }
        {
          type = "split-column";
          widgets = [
            {
              type = "hacker-news";
              limit = 30;
              collapse-after = 15;
            }
            {
              type = "rss";
              title = "Feeds";
              cache = "890s";
              style = "detailed-list";
              collapse-after = 7;
              title-url = "https://www.inoreader.com/all_articles";
              feeds = [
                {
                  title = "Inoreader";
                  url = "https://www.inoreader.com/stream/user/1004648594/tag/all-articles";
                }
              ];
            }
          ];
        }
        {
          type = "monitor";
          title = "Other services";
          style = "compact";
          cache = "290s";
          sites = otherSites;
        }
      ];
    }
  ];
}
