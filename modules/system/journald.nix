{
  flake.modules.nixos.journald = {
    config,
    lib,
    ...
  }: {
    # Ungated: the cap is about disk, and the WSL VHD never shrinks on its own.
    # mkDefault so a host wanting more history can raise SystemMaxUse with a plain assignment.
    services.journald.settings.Journal = {
      # A pocketnix guest's module caps it to what fits on a phone.
      SystemMaxUse = lib.mkIf (!config.fireproof.pocketnix.enable) (lib.mkDefault "2G");
      SystemMaxFileSize = lib.mkDefault "128M";
      MaxRetentionSec = lib.mkDefault "2week";
    };
  };
}
