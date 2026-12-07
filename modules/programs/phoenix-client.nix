{
  flake.modules.homeManager.phoenix-client = {
    config,
    lib,
    ...
  }: let
    client = import ./_phoenix-client.nix {inherit config;};
  in {
    config = lib.mkIf client.enabled {
      # Shared by Claude Code and Pi tracing, independently of the Phoenix CLI.
      age.secrets.phoenix-client-key = {
        file = client.secret;
        description = "Phoenix system API key";
        issuer = "own Phoenix";
        roll = "manual";
        inherit (client) path;
        mode = "0600";
      };
    };
  };
}
