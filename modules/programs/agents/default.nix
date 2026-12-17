{
  flake.modules.homeManager.agents = {
    config,
    lib,
    pkgs,
    ...
  }: {
    config = lib.mkIf config.fireproof.dev.enable (lib.mkMerge [
      (lib.mkIf config.fireproof.dev.copilot.enable {
        programs.github-copilot-cli = {
          enable = true;
          # Stable node: unstable's would be a second ~130 MB nodejs + icu in the closure.
          package = pkgs.unstable.github-copilot-cli.override {inherit (pkgs) nodejs;};
          # Pulls in programs.mcp.servers (see modules/programs/mcp/default.nix).
          enableMcpIntegration = true;
          # Shared by every agent; keep it agent-agnostic.
          context = builtins.readFile ../agent-context.md;
          # An attrset, not a linkFarm: the module pathIsDirectory-checks a path, which on a derivation is IFD.
          skills = config.fireproof.agents.skills;
          lspServers =
            lib.mapAttrs (_: s: {
              inherit (s) command args;
              fileExtensions = s.extensionToLanguage;
            })
            config.fireproof.agents.lspServers;
        };
      })

      (lib.mkIf config.fireproof.dev.pi.enable {
        age.secrets.tensorx-api-key = {
          file = ./tensorx-api-key.age;
          description = "TensorX key";
          issuer = "TensorX";
          roll = "manual";
          mode = "0600";
        };
        age.secrets.opencode-go-api-key = {
          file = ./opencode-go-api-key.age;
          description = "OpenCode Go key";
          issuer = "OpenCode";
          roll = "manual";
          mode = "0600";
        };
        age.secrets.command-code-api-key = {
          file = ./command-code-api-key.age;
          description = "Command Code key";
          issuer = "Command Code";
          roll = "manual";
          mode = "0600";
        };
        age.secrets.mistral-api-key = {
          file = ./mistral-api-key.age;
          description = "Mistral La Plateforme API key";
          issuer = "Mistral";
          roll = "manual";
          mode = "0600";
        };
        # The Kimi Code plan's API key: the pi provider and ai-usage both read it.
        age.secrets.kimi-coding-api-key = {
          file = ./kimi-coding-api-key.age;
          description = "Kimi Code plan key";
          issuer = "Kimi";
          roll = "manual";
          mode = "0600";
        };
      })

      # typesafe's classifier models, which only pi's codemode can call.
      (lib.mkIf config.fireproof.dev.pi.enable {
        age.secrets.typesafe-api-key = {
          file = ./typesafe-api-key.age;
          description = "typesafe key";
          issuer = "typesafe";
          roll = "manual";
          mode = "0600";
        };
      })
    ]);
  };
}
