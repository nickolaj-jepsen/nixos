# Wires nickolaj-jepsen/agents into home-manager: its skills (`lib.skills`) go into the
# fireproof.agents.skills registry, and its plugins (`lib.pluginsFor`) are exposed via
# fireproof.agents.plugins. Third party skills are registered by their feature leaves
# instead (e.g. gh-stack in git.nix).
{inputs, ...}: {
  flake.modules.homeManager.agent-skills = {
    config,
    lib,
    pkgs,
    ...
  }: {
    options.fireproof.agents.plugins = lib.mkOption {
      type = lib.types.attrs;
      readOnly = true;
      internal = true;
      # The Claude half is validated and tested against the unwrapped package
      # (`programs.claude-code.package`), not the wrapper — the wrapper's settings
      # are built from these paths, so using it here would recurse.
      default = inputs.agents.lib.pluginsFor {
        inherit pkgs;
        claude-code = config.programs.claude-code.package;
      };
      description = "Pinned plugins from nickolaj-jepsen/agents, built for this system and Claude Code.";
    };

    config.fireproof.agents.skills = inputs.agents.lib.skills;
  };
}
