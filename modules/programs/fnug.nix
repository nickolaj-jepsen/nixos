{
  flake.modules.homeManager.fnug = {
    config,
    lib,
    pkgs,
    ...
  }: {
    config = lib.mkIf config.fireproof.dev.enable {
      # 26.11's Rust builds set LIBGIT2_NO_VENDOR, and fnug's flake has pkg-config but no libgit2.
      # Drop this once fnug's flake lists libgit2 in buildInputs.
      home.packages = [
        (pkgs.fnug.overrideAttrs (old: {
          buildInputs = (old.buildInputs or []) ++ [pkgs.libgit2];
        }))
      ];
    };
  };
}
