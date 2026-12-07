{
  flake.modules.nixos.homelab-notify = {
    config,
    lib,
    ...
  }: {
    config = lib.mkIf config.fireproof.homelab.enable {
      # #sys-info: every in-repo sender reads DISCORD_WEBHOOK_SYS_INFO from this file.
      age.secrets.discord-webhook-sys-info = {
        file = ../../secrets/hosts/homelab/discord-webhook-sys-info.age;
        description = "Discord webhook URL, as DISCORD_WEBHOOK_SYS_INFO";
        issuer = "Discord";
        roll = "manual";
      };
    };
  };
}
