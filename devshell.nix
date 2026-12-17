{
  perSystem = {
    config,
    pkgs,
    ...
  }: {
    devShells.default = pkgs.mkShell {
      name = "nixos-config";
      # treefmt plus every formatter `nix fmt` runs, and the ty and python3 of the python-types
      # check, at the same versions.
      inputsFrom = [config.treefmt.build.devShell config.checks.python-types];
      packages = with pkgs; [
        # Nix tools
        nix-diff # Compare derivations
        nix-tree # Visualize dependencies
        nvd # Nix version diff
        nix-output-monitor # Pretty `nix build` output for `just build`
        nurl # Generate Nix fetcher calls from URLs

        config.packages.age-secrets # `just secret <verb>` runs it; also puts age and age-plugin-yubikey on PATH

        just
      ];
    };
  };
}
