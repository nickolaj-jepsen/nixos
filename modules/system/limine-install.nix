# nixpkgs' Limine installer hashes the kernel and initrd of every boot entry for
# validateChecksums, once per entry: 12 hashes of the same 4 files (~725 MB) and
# ~0.9s on every switch. This swaps in nixpkgs' own module with that hash cached
# per file, so each is hashed once (~0.3s); limine.conf comes out byte for byte the same.
# Patched at eval time from the pinned nixpkgs: drop this file once nixpkgs caches it.
{
  flake.modules.nixos.limine-install = {
    lib,
    modulesPath,
    ...
  }: let
    dir = "${modulesPath}/system/boot/loader/limine";
    # A '' string drops the common indentation; the hashing block sits inside a function.
    inFunction = lib.replaceStrings ["\n    "] ["\n        "];
    # Each `from` must occur in the file, or nixpkgs changed under the patch.
    patch = file: replacements: let
      text = builtins.readFile "${dir}/${file}";
      missing = lib.filter (from: !lib.hasInfix from text) (lib.attrNames replacements);
    in
      lib.throwIf (missing != []) "modules/system/limine-install.nix: nixpkgs' ${file} changed; check whether it still needs this patch"
      (builtins.replaceStrings (lib.attrNames replacements) (lib.attrValues replacements) text);

    install = builtins.toFile "limine-install.py" (patch "limine-install.py" {
      "entry_payloads: dict[str, str] = {}\n" = ''
        entry_payloads: dict[str, str] = {}
        checksums: dict[str, str] = {}
      '';
      ${
        "    "
        + inFunction ''
          if config("validateChecksums"):
              with open(path, "rb") as file:
                  b2sum = hashlib.blake2b()
                  b2sum.update(file.read())

                  result += f"#{b2sum.hexdigest()}"
        ''
      } =
        "    "
        + inFunction ''
          if config("validateChecksums"):
              if path not in checksums:
                  with open(path, "rb") as file:
                      b2sum = hashlib.blake2b()
                      b2sum.update(file.read())
                      checksums[path] = b2sum.hexdigest()

              result += f"#{checksums[path]}"
        '';
    });

    # A function of the script, so its store path reaches the module as a value with its context.
    module =
      import (builtins.toFile "limine.nix" ("limineInstall: "
          + patch "limine.nix" {"src = ./limine-install.py;" = "src = limineInstall;";}));
  in {
    disabledModules = ["system/boot/loader/limine/limine.nix"];
    imports = [
      {
        _file = "${dir}/limine.nix, patched by modules/system/limine-install.nix";
        imports = [(module install)];
      }
    ];
  };
}
