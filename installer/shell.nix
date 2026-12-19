# The fleet's shell, editor and small tools for the image's live user. Only leaves that need
# no secret: the image is unencrypted.
{
  config,
  inputs,
  lib,
  ...
}: let
  inherit (inputs.self) modules;
  inherit (config.fireproof) username;
in {
  imports = [
    inputs.home-manager.nixosModules.home-manager
    modules.nixos.theme
    modules.nixos.core
    modules.nixos.fish
    modules.nixos.time
    modules.nixos.keyd
  ];

  # Terminfo for every terminal there is builds and ships dozens of terminal emulators.
  environment.enableAllTerminfo = lib.mkForce false;

  home-manager = {
    useUserPackages = true;
    useGlobalPkgs = true;
    users.${username} = {
      imports = with modules.homeManager; [
        fireproof-options
        theme
        core
        fish
        git
        just
        modern-cli
        neovim
        zoxide
      ];
      fireproof = {
        inherit username;
        inherit (config.fireproof) hostname;
      };
      home.stateVersion = "25.11";
    };
  };
}
