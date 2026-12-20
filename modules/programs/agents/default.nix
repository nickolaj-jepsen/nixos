{
  flake.modules.homeManager.agents = {
    config,
    lib,
    ...
  }: {
    config = lib.mkIf config.fireproof.dev.pi.enable {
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
      # typesafe's classifier models, which only pi's codemode can call.
      age.secrets.typesafe-api-key = {
        file = ./typesafe-api-key.age;
        description = "typesafe key";
        issuer = "typesafe";
        roll = "manual";
        mode = "0600";
      };
    };
  };
}
