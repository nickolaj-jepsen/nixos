# A second nginx log that may leave the house: no address, user agent, query or full path.
# Alloy counts it and ships it; fail2ban keeps reading the full one in /var/log/nginx.
{
  flake.modules.nixos.web-log = {
    config,
    lib,
    ...
  }: let
    dir = "/var/log/nginx-shared";
    group = "nginx-shared";
  in {
    config = lib.mkIf config.fireproof.homelab.enable {
      # Its own group: joining nginx would let Alloy read the full log and the TLS keys.
      users.groups.${group} = {};
      systemd.services.alloy.serviceConfig.SupplementaryGroups = [group];

      # setgid, so the files nginx creates here belong to the group.
      systemd.tmpfiles.rules = ["d ${dir} 2750 nginx ${group} -"];
      systemd.services.nginx.serviceConfig.ReadWritePaths = [dir];

      services.nginx.appendHttpConfig = ''
        geo $client_from {
          default public;
          127.0.0.0/8 self;
          ::1 self;
          10.0.0.0/8 home;
          172.16.0.0/12 home;
          192.168.0.0/16 home;
          fc00::/7 home;
          fe80::/10 home;
          100.64.0.0/10 tailnet;
          fd7a:115c:a1e0::/48 tailnet;
        }
        map $status $status_class {
          default other;
          ~^2 2xx;
          ~^3 3xx;
          ~^4 4xx;
          ~^5 5xx;
        }
        # From $request_uri: the SSO gate rewrites $uri. Share keys and tokens come after the first part.
        map $request_uri $path_start {
          default /;
          "~^[^?]*\.narinfo(\?|$)" narinfo;
          "~^(?<path_part>/[^/?]{0,40})" $path_part;
        }
        # $server_name and not $host, which is whatever the client sends.
        log_format shared escape=json '{"ts":"$time_iso8601","vhost":"$server_name","path":"$path_start",'
                                      '"status":"$status","class":"$status_class","bytes":"$body_bytes_sent",'
                                      '"app_seconds":"$upstream_header_time","from":"$client_from"}';
        access_log ${dir}/access.json shared;
      '';

      services.logrotate.settings.nginx-shared = {
        files = "${dir}/*.json";
        frequency = "daily";
        rotate = 2;
        su = "nginx ${group}";
        inherit (config.services.logrotate.settings.nginx) postrotate;
      };
    };
  };
}
