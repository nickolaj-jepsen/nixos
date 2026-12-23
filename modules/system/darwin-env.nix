# Propagate home.sessionVariables into macOS's GUI launchd domain so
# Spotlight/Dock-launched apps see the same env (GRADLE_USER_HOME, KUBECONFIG,
# DS_BW_BIN, etc.) that Linux passes via systemd.user.sessionVariables.
{
  flake.modules.homeManager.darwin-env = {
    config,
    lib,
    pkgs,
    ...
  }: let
    rawVars = config.home.sessionVariables;
    vars =
      lib.mapAttrs
      (_: v: builtins.replaceStrings ["$HOME"] [config.home.homeDirectory] (toString v))
      (lib.filterAttrs (k: v: k != "TERMINFO_DIRS" && toString v != "") rawVars);
    script = pkgs.writeShellScript "darwin-session-vars" (
      lib.concatStringsSep "\n" (
        lib.mapAttrsToList (k: v: "/bin/launchctl setenv ${lib.escapeShellArg k} ${lib.escapeShellArg v}") vars
      )
    );
  in {
    config = lib.mkIf (pkgs.stdenv.hostPlatform.isDarwin && vars != {}) {
      launchd.agents.session-vars = {
        enable = true;
        config = {
          ProgramArguments = ["${script}"];
          RunAtLoad = true;
          ProcessType = "Background";
        };
      };
      # Best-effort so headless SSH switches succeed without a GUI launchd domain.
      home.activation.darwinSessionVars = lib.hm.dag.entryAfter ["writeBoundary"] ''
        $DRY_RUN_CMD ${script} 2>/dev/null || true
      '';
    };
  };
}
