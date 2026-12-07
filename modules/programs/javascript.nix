{
  flake.modules.homeManager.javascript = {
    config,
    lib,
    pkgs,
    ...
  }: {
    config = lib.mkIf config.fireproof.dev.enable (lib.mkMerge [
      {
        home.packages = [
          pkgs.unstable.nodejs
          pkgs.unstable.pnpm
          pkgs.unstable.turbo
        ];
      }
      # The key nickolaj-jepsen/agents' CI signs its turbo remote cache with; that repo's .envrc
      # exports it from this file. Without it turbo counts every remote hit as a miss, silently.
      # Left out until `just secret edit turbo-signature-key` has made the file.
      (lib.mkIf (builtins.pathExists ../../secrets/turbo-signature-key.age) {
        age.secrets.turbo-signature-key = {
          file = ../../secrets/turbo-signature-key.age;
          description = "Turbo remote-cache signing key";
          issuer = "in-house, shared with the agents repo's CI";
          roll = "auto";
          path = "${config.xdg.configHome}/turborepo/signature-key";
          mode = "0600";
        };
        home.sessionVariables.TURBO_REMOTE_CACHE_SIGNATURE_KEY_FILE = config.age.secrets.turbo-signature-key.path;
      })
    ]);
  };
}
