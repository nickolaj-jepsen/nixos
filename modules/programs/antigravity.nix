# Google Antigravity: the CLI (`agy`) and the desktop app, with the skills, context and MCP
# servers every other agent gets. The app, the CLI and the IDE all read ~/.gemini/config, so
# one copy there serves them all. Both packages come from nixpkgs-unstable; on the Mac the app
# is the `antigravity` cask. No LSP: Antigravity documents no way to configure a server.
{
  flake.modules.darwin.antigravity = {
    config,
    lib,
    ...
  }: {
    config = lib.mkIf (config.fireproof.desktop.enable && config.fireproof.dev.enable && config.fireproof.dev.profile == "full" && config.fireproof.trusted) {
      homebrew.casks = ["antigravity"];
    };
  };

  flake.modules.homeManager.antigravity = {
    config,
    lib,
    pkgs,
    ...
  }: let
    agentScope = import ./_agent-scope.nix {inherit pkgs lib;};
    agy = pkgs.writeShellScriptBin "agy" ''
      # It otherwise updates itself in the background, past the version pinned here.
      export AGY_CLI_DISABLE_AUTO_UPDATE=true
      ${agentScope "agy"}
      exec ${lib.getExe pkgs.unstable.antigravity-cli} "$@"
    '';
  in {
    config = lib.mkIf (config.fireproof.dev.enable && config.fireproof.dev.profile == "full" && config.fireproof.trusted) (lib.mkMerge [
      {
        programs.antigravity-cli = {
          enable = true;
          package = agy;
          # Pulls in programs.mcp.servers (see modules/programs/mcp/default.nix).
          enableMcpIntegration = true;
          # The app and the CLI write their own changes to the MCP file, so merge into it.
          mutableSettings = true;
          context.AGENTS = ./agent-context.md;
        };

        # Not the module's `skills`: that is the CLI's own directory, which the app never reads.
        home.file =
          lib.mapAttrs' (name: source: lib.nameValuePair ".gemini/config/skills/${name}" {inherit source;})
          config.fireproof.agents.skills;
      }
      (lib.mkIf (config.fireproof.desktop.enable && pkgs.stdenv.hostPlatform.isLinux) {
        home.packages = [pkgs.unstable.antigravity-hub];
        # The browser sign-in returns through this link; the managed mimeapps list would
        # otherwise drop the handler.
        xdg.mimeApps.defaultApplications."x-scheme-handler/antigravity" = "antigravity-hub.desktop";
      })
    ]);
  };
}
