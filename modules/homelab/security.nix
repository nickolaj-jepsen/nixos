{
  flake.modules.nixos.homelab-security = {
    config,
    lib,
    pkgs,
    ...
  }: let
    # nginx's access log is file-only, so these jails can't use the module's default systemd backend.
    accessLogJail = {
      enabled = true;
      port = "http,https";
      backend = "auto";
      logpath = "/var/log/nginx/access.log";
    };
  in {
    config = lib.mkIf config.fireproof.homelab.enable {
      # Port 22 is public here; deploys log in as the user and sudo.
      services.openssh.settings.PermitRootLogin = "no";
      fireproof.homelab.exposure.ports."tcp/22" = "sshd: keys only, no root login, fail2ban";

      services.fail2ban = {
        enable = true;
        maxretry = 5;
        ignoreIP = [
          "10.0.0.0/8"
          "172.16.0.0/12"
          "192.168.0.0/16"
          "100.64.0.0/10" # tailnet
        ];
        # A flat 10 minutes let the same addresses cycle back in dozens of times.
        # Doubles per repeat, counted across jails, up to a week.
        bantime-increment = {
          enable = true;
          maxtime = "168h";
          overalljails = true;
        };
        # Ban history is forgotten after a day by default, which would reset the count.
        daemonSettings.Definition.dbpurgeage = "30d";
        jails = {
          nginx-http-auth.settings = {
            enabled = true;
            port = "http,https";
          };
          nginx-botsearch.settings = accessLogJail;
          nginx-bad-request.settings = accessLogJail;
        };
      };
      # The SCTP local root that NGINX2Root chains with has no kernel fix yet, and
      # nothing here uses SCTP. Remove once the kernel is patched.
      boot.extraModprobeConfig = ''
        install sctp ${pkgs.coreutils}/bin/false
      '';

      # fail2ban refuses to start when a jail's logpath doesn't exist yet.
      systemd.services.fail2ban.after = ["nginx.service"];

      # At a rotation a jail's reader can lose the system journal and keep only a user's, which fail2ban
      # takes for healthy (_journalAlive): the ssh jail then saw nothing for days, until a restart.
      # journald renames this file when it rotates, and bans survive a restart.
      systemd.paths.fail2ban-rotation = {
        description = "Watch for a journal rotation";
        wantedBy = ["multi-user.target"];
        pathConfig.PathChanged = "/var/log/journal/%m/system.journal";
      };
      systemd.services.fail2ban-rotation = {
        description = "Restart fail2ban after a journal rotation";
        serviceConfig = {
          Type = "oneshot";
          # The new file has to be there first.
          ExecStartPre = "${pkgs.coreutils}/bin/sleep 5";
          ExecStart = "${config.systemd.package}/bin/systemctl try-restart fail2ban.service";
        };
      };
    };
  };
}
