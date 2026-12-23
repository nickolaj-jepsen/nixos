{
  flake.modules.nixos.tailscale = {
    config,
    lib,
    ...
  }: let
    cfg = config.fireproof.tailscale;
  in {
    config = lib.mkIf cfg.enable {
      age.secrets = lib.mkIf cfg.autoLogin {
        tailscale-authkey = {
          file = ./tailscale-authkey.age;
          description = "Tailscale OAuth client secret, tag:fireproof";
          issuer = "Tailscale";
          roll = "manual";
        };
      };

      services.tailscale = {
        enable = true;
        extraSetFlags =
          ["--operator=${config.fireproof.username}"]
          # ts-input's 100.64.0.0/10 anti-spoof drop eats sshuttle's REDIRECT replies on lo
          ++ lib.optional config.fireproof.scripts.tunnel-home.enable "--netfilter-mode=nodivert";
        # The key is an OAuth client secret (never expires) — it must tag the node,
        # and tagged nodes have no key expiry, so enrolment is set-and-forget.
        authKeyFile = lib.mkIf cfg.autoLogin config.age.secrets.tailscale-authkey.path;
        # --reset because `tailscale up` refuses to run while a non-default pref it
        # doesn't mention is set, and the --operator above is exactly that (it lands
        # in prefs via `tailscale set`, which re-runs after autoconnect anyway).
        extraUpFlags = lib.mkIf cfg.autoLogin ["--reset" "--advertise-tags=tag:fireproof"];
      };

      # Upstream orders autoconnect only after tailscaled; on a slow DHCP (phone-vm) it ran before DNS and failed.
      systemd.services.tailscaled-autoconnect = lib.mkIf cfg.autoLogin {
        after = ["network-online.target"];
        wants = ["network-online.target"];
      };

      # Manual-login hosts may be pointed at a tailnet other than the personal
      # one, so only auto-enrolled hosts trust the interface.
      networking.firewall.trustedInterfaces = lib.mkIf cfg.autoLogin ["tailscale0"];
    };
  };

  # macOS counterpart: the GUI client as a Homebrew cask (the standalone build,
  # not the sandboxed Mac App Store one). The Mac logs in by hand.
  flake.modules.darwin.tailscale = {
    config,
    lib,
    ...
  }: {
    config = lib.mkIf config.fireproof.tailscale.enable {
      homebrew.casks = ["tailscale-app"];
      fireproof.desktop.autostart = ["Tailscale"];
    };
  };

  # Expose the standalone app's CLI on PATH (mirrors obsidian-cli).
  flake.modules.homeManager.tailscale = {
    config,
    lib,
    pkgs,
    ...
  }: {
    config = lib.mkIf (config.fireproof.tailscale.enable && pkgs.stdenv.hostPlatform.isDarwin) {
      home.packages = [
        (pkgs.writeShellScriptBin "tailscale" ''
          exec /Applications/Tailscale.app/Contents/MacOS/Tailscale "$@"
        '')
      ];
    };
  };
}
