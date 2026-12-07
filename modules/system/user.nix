{
  flake.modules.nixos.user = {
    config,
    lib,
    ...
  }: let
    inherit (config.fireproof) username;
    inherit (config.age) secrets;
  in {
    age.secrets.hashed-user-password = {
      file = ../../secrets/hashed-user-password.age;
      description = "Login password hash";
      issuer = "in-house (mkpasswd)";
      roll = "scriptable";
    };

    users.users.${username} = {
      isNormalUser = true;
      extraGroups = ["wheel"];
      hashedPasswordFile = lib.mkDefault secrets.hashed-user-password.path;
    };
  };
}
