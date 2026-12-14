{fpLib, ...}: {
  flake.modules.nixos.sso-proxy = {
    config,
    lib,
    pkgs,
    ...
  }: let
    rootDomain = config.fireproof.homelab.domain;
    idmDomain = "idm.${rootDomain}";
    oathproxyDomain = "oauth2-proxy.${rootDomain}";
  in {
    config = lib.mkIf config.fireproof.homelab.enable {
      # Declared in sso/kanidm.nix; oauth2-proxy reads it too.
      age.secrets.kanidm-oauth2-proxy.restartServices = ["oauth2-proxy"];
      # A new value signs everyone out, nothing more.
      age.secrets.oauth2-proxy-cookie = {
        file = ./oauth2-proxy-cookie.age;
        description = "oauth2-proxy cookie secret";
        issuer = "in-house";
        roll = "auto";
        generate = "{key32}";
        restartServices = ["oauth2-proxy"];
      };

      fireproof.homelab.exposure.publicVhosts."${oathproxyDomain}" = "the SSO gate's own sign-in and callback endpoints";
      services.nginx.virtualHosts."${oathproxyDomain}" = fpLib.mkVirtualHost {
        port = 4180;
        websockets = true;
      };

      services.oauth2-proxy = {
        enable = true;
        provider = "oidc";
        reverseProxy = true;
        trustedProxyIP = ["127.0.0.1" "::1"];
        redirectURL = "https://${oathproxyDomain}/oauth2/callback";
        # Each Kanidm client has an issuer of its own, named after it.
        oidcIssuerUrl = "https://${idmDomain}/oauth2/openid/oauth2-proxy";
        clientID = "oauth2-proxy";
        # Read through systemd credentials, so the kanidm-owned file serves both. Never
        # also set a client secret through keyFile: oauth2-proxy prefers that one.
        clientSecretFile = config.age.secrets.kanidm-oauth2-proxy.path;
        cookie.secretFile = config.age.secrets.oauth2-proxy-cookie.path;
        # Never the `groups` scope: Kanidm then overwrites the claim map's `groups`
        # (sso/kanidm.nix) with group UUIDs and SPNs, and allowed_groups matches nothing.
        scope = "openid email profile";
        passBasicAuth = true;
        setXauthrequest = true;
        nginx.domain = oathproxyDomain;
        email.domains = ["*"];
        extraConfig = {
          whitelist-domain = ".${rootDomain}";
          cookie-domain = ".${rootDomain}";
          # Kanidm requires PKCE.
          code-challenge-method = "S256";
        };
      };

      # oauth2-proxy exits on the first OIDC discovery failure, which made every switch
      # that restarted the identity provider end in "units failed". Poll for 2 min.
      systemd.services.oauth2-proxy = {
        after = ["kanidm.service" "nginx.service"];
        wants = ["kanidm.service"];
        # Without a start limit the ~125 s probe-plus-restart cycle never accumulates
        # inside systemd's default 10 s window, so a genuinely broken provider would spin
        # forever while the unit still reported "running" instead of failing.
        startLimitIntervalSec = 900;
        startLimitBurst = 5;
        serviceConfig = {
          Restart = "always";
          RestartSec = "5s";
          TimeoutStartSec = "3min";
          ExecStartPre = lib.getExe (pkgs.writeShellApplication {
            name = "oauth2-proxy-wait-for-kanidm";
            runtimeInputs = [pkgs.curl pkgs.coreutils];
            text = ''
              # --max-time keeps the loop inside TimeoutStartSec: curl's default connect
              # timeout is 300 s, so one black-holed attempt would outlast the unit.
              for _ in $(seq 1 60); do
                curl -fsS --max-time 5 -o /dev/null "${config.services.oauth2-proxy.oidcIssuerUrl}/.well-known/openid-configuration" && exit 0
                sleep 2
              done
              echo "kanidm not reachable after 120 s, starting anyway" >&2
            '';
          });
        };
      };
    };
  };
}
