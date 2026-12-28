# The homelab's exposure policy. Default: the firewall is shut, every nginx vhost
# sits behind the SSO gate, sshd takes keys only, containers publish on loopback.
# Each departure is declared in fireproof.homelab.exposure with its reason, beside
# the service that needs it; `just eval fireproof.homelab.exposure homelab` lists them.
{
  flake.modules.nixos.homelab-exposure = {
    config,
    lib,
    ...
  }: let
    cfg = config.fireproof.homelab.exposure;
    fw = config.networking.firewall;
    ssh = config.services.openssh.settings;
    vhosts = config.services.nginx.virtualHosts;
    gated = config.services.oauth2-proxy.nginx.virtualHosts;

    # Both directions: an opening nobody declared, and a declaration nothing backs any more.
    declared = what: actual: listed: fix: let
      missing = lib.subtractLists listed actual;
      stale = lib.subtractLists actual listed;
    in [
      {
        assertion = missing == [];
        message = "homelab exposure: ${what} not declared: ${lib.concatStringsSep ", " missing}. ${fix} Declare it in fireproof.homelab.exposure, with the reason, only when it is meant to be reachable.";
      }
      {
        assertion = stale == [];
        message = "homelab exposure: ${what} declared but no longer true: ${lib.concatStringsSep ", " stale}. Remove the entry from fireproof.homelab.exposure.";
      }
    ];

    openings = prefix: o:
      map (p: "${prefix}tcp/${toString p}") o.allowedTCPPorts
      ++ map (p: "${prefix}udp/${toString p}") o.allowedUDPPorts
      ++ map (r: "${prefix}tcp/${toString r.from}-${toString r.to}") o.allowedTCPPortRanges
      ++ map (r: "${prefix}udp/${toString r.from}-${toString r.to}") o.allowedUDPPortRanges;
    openPorts = openings "" fw ++ lib.concatLists (lib.mapAttrsToList (iface: openings "${iface}:") fw.interfaces);

    loopbackOnly = vh: vh.listen != [] && lib.all (l: lib.elem l.addr ["127.0.0.1" "::1" "[::1]" "localhost"]) vh.listen;
    rejectsAll = vh: vh.rejectSSL && lib.all (l: l.return != null) (lib.attrValues vh.locations);
    ungatedVhosts = lib.attrNames (lib.filterAttrs (name: vh: !(gated ? ${name}) && !loopbackOnly vh && !rejectsAll vh) vhosts);

    gateOff = l: builtins.match ".*auth_request[ \t]+off.*" (lib.replaceStrings ["\n"] [" "] l.extraConfig) != null;
    # The oauth2-proxy module's own two locations.
    gateInternal = ["= /oauth2/auth" "@redirectToAuth2ProxyLogin"];
    ungatedLocations = lib.concatLists (lib.mapAttrsToList (
        name: vh:
          lib.optionals (gated ? ${name})
          (map (loc: "${name} ${loc}") (lib.attrNames (lib.filterAttrs (loc: l: !lib.elem loc gateInternal && gateOff l) vh.locations)))
      )
      vhosts);
    declaredLocations = lib.concatLists (lib.mapAttrsToList (name: locs: map (loc: "${name} ${loc}") (lib.attrNames locs)) cfg.ungatedLocations);

    containers = config.virtualisation.oci-containers.containers;
    publishes = o: lib.hasPrefix "-p" o || lib.hasPrefix "--publish" o;
    hasHostNetwork = opts:
      lib.any (o: o == "--network=host" || o == "--net=host") opts
      || lib.any (i: lib.elem (builtins.elemAt opts i) ["--network" "--net"] && builtins.elemAt opts (i + 1) == "host") (lib.range 0 (lib.length opts - 2));
    publicContainers = lib.attrNames (lib.filterAttrs (_: c: lib.any (p: !lib.hasPrefix "127.0.0.1:" p) c.ports || lib.any publishes c.extraOptions || hasHostNetwork c.extraOptions) containers);

    # Known by name only: nothing in a unit says that it lets the other end in.
    tunnels = lib.filter (name: builtins.match ".*(pdc|cloudflared|ngrok|frpc|rathole|chisel|autossh).*" name != null) (lib.attrNames config.systemd.services);

    acceptsByHand = lib.any (s: lib.hasInfix "ACCEPT" s || lib.hasInfix "nixos-fw-accept" s || lib.hasInfix " accept" s) [fw.extraCommands (fw.extraInputRules or "")];
  in {
    options.fireproof.homelab.exposure = {
      ports = lib.mkOption {
        type = lib.types.attrsOf lib.types.str;
        default = {};
        example = {"tcp/443" = "nginx";};
        description = "Firewall openings and why: \"<proto>/<port>\", or \"<interface>:<proto>/<port>\" for one interface.";
      };
      publicVhosts = lib.mkOption {
        type = lib.types.attrsOf lib.types.str;
        default = {};
        description = "nginx vhosts served without the SSO gate, and why.";
      };
      ungatedLocations = lib.mkOption {
        type = lib.types.attrsOf (lib.types.attrsOf lib.types.str);
        default = {};
        example = {"radarr.example.com"."/api" = "API-key clients";};
        description = "Locations that switch the gate off inside an SSO-gated vhost, and why: vhost, then location.";
      };
      tunnels = lib.mkOption {
        type = lib.types.attrsOf (lib.types.submodule {
          options = {
            target = lib.mkOption {
              type = lib.types.str;
              example = "127.0.0.1:5432";
              description = "The one address the other end can reach.";
            };
            reason = lib.mkOption {type = lib.types.str;};
          };
        });
        default = {};
        description = "Services that connect out and let the other end in, past the firewall: systemd service, then what it reaches and why.";
      };
    };

    config = lib.mkIf config.fireproof.homelab.enable {
      assertions =
        declared "firewall opening" openPorts (lib.attrNames cfg.ports)
        "Bind the service to 127.0.0.1 and put it behind nginx instead (an openFirewall option usually caused this)."
        ++ declared "nginx vhost without the SSO gate" ungatedVhosts (lib.attrNames cfg.publicVhosts)
        "Gate it with services.oauth2-proxy.nginx.virtualHosts.<name>.allowed_groups."
        ++ declared "location that switches the SSO gate off" ungatedLocations declaredLocations
        "Drop the `auth_request off`."
        ++ declared "outbound tunnel" tunnels (lib.attrNames cfg.tunnels)
        "Remove the tunnel and publish through nginx instead."
        ++ [
          {
            assertion = fw.enable && lib.subtractLists ["lo" "tailscale0"] fw.trustedInterfaces == [];
            message = "homelab exposure: the firewall must stay on, and only lo and tailscale0 (the private tailnet) may be trusted interfaces.";
          }
          {
            assertion = !acceptsByHand && config.networking.nat.forwardPorts == [];
            message = "homelab exposure: hand-written accept rules and port forwards bypass the declared openings; use allowedTCPPorts/allowedUDPPorts so fireproof.homelab.exposure.ports sees them.";
          }
          {
            assertion = !ssh.PasswordAuthentication && !ssh.KbdInteractiveAuthentication && ssh.PermitRootLogin == "no";
            message = "homelab exposure: sshd is public here, so it takes keys only and no root login.";
          }
          {
            # Docker publishes straight into iptables, past the NixOS firewall.
            assertion = publicContainers == [];
            message = "homelab exposure: containers must publish on 127.0.0.1 only (ports = [\"127.0.0.1:<host>:<container>\"]) and be reached through nginx: ${lib.concatStringsSep ", " publicContainers}.";
          }
          {
            assertion = lib.attrNames (lib.filterAttrs (_: vh: vh.default) vhosts) == ["_"] && rejectsAll vhosts."_";
            message = "homelab exposure: the default nginx server must stay the reject-all \"_\" vhost, so bare-IP and unknown-name requests reach no backend.";
          }
        ];
    };
  };
}
