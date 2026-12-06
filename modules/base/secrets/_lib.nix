# What the system half (nixos.nix) and the user half (home-manager.nix) share.
{lib}: rec {
  secretsRoot = ../../../secrets;

  # A file as secrets/manifest.json and pkgs/age-secrets name it: relative to secrets/.
  relative = root: file: lib.removePrefix "./" (lib.path.removePrefix root file);

  # The age.* options of one half. `perSecret` adds what only the system half has.
  options = {
    identity,
    dir,
    perSecret ? (_: {}),
  }: {
    identity = lib.mkOption {
      type = lib.types.str;
      default = identity;
      description = "The age identity this half decrypts with; `just host-enrol` creates it.";
    };
    dir = lib.mkOption {
      type = lib.types.str;
      default = dir;
      readOnly = true;
      description = "Where the plaintext appears, one file per secret.";
    };
    root = lib.mkOption {
      type = lib.types.path;
      default = secretsRoot;
      internal = true;
      description = "The tree holding the encrypted files, hosts/<host>/*.pub and manifest.json; the VM test points it at fixtures.";
    };
    secrets = lib.mkOption {
      default = {};
      type = lib.types.attrsOf (lib.types.submodule ({
        name,
        config,
        ...
      }: {
        options =
          {
            file = lib.mkOption {
              type = lib.types.path;
              description = "The encrypted file, somewhere under secrets/.";
            };
            path = lib.mkOption {
              type = lib.types.str;
              default = "${dir}/${name}";
              description = "Where the plaintext appears. Anything but the default becomes a symlink to the default.";
            };
            mode = lib.mkOption {
              type = lib.types.str;
              default = "0400";
            };
            generate = lib.mkOption {
              type = lib.types.nullOr lib.types.str;
              default = null;
              example = "[admins]\nadmin = {password}\n";
              description = ''
                Makes the secret one this repo invents: `just secret-rotate` writes the file
                from this template, the first time and every time after.
                {password} is 48 random letters and digits.
                Never for a value that encrypts stored data: a new one cannot read the old data.
              '';
            };
          }
          // perSecret config;
      }));
    };
  };

  installer = pkgs:
    pkgs.writeShellApplication {
      name = "age-secrets-install";
      runtimeInputs = [pkgs.age pkgs.coreutils pkgs.gnugrep] ++ lib.optional pkgs.stdenv.hostPlatform.isLinux pkgs.util-linux;
      text = builtins.readFile ./_install.sh;
    };

  # The file _install.sh reads: one line per secret of `cfg`, the age options of one half.
  # Building it is also the check that `reader` (<host>/system or <host>/user) can decrypt
  # them all. age files do not say who can read them, so the answer comes from
  # manifest.json, which pkgs/age-secrets writes.
  #
  # A throw, not `assertions`: home-manager hands out no config at all while an assertion
  # fails, and secretsPlan must stay readable exactly then, to fix it.
  table = pkgs: reader: cfg: let
    pub = cfg.root + "/hosts/${reader}.pub";
    # Same as fingerprint() in pkgs/age-secrets/age_secrets.py.
    fingerprint = builtins.substring 0 16 (builtins.hashString "sha256" (lib.trim (builtins.readFile pub)));
    manifest = lib.optionalAttrs (builtins.pathExists (cfg.root + "/manifest.json")) (lib.importJSON (cfg.root + "/manifest.json"));

    files = lib.unique (lib.mapAttrsToList (_: secret: secret.file) cfg.secrets);
    missing = lib.filter (file: !builtins.pathExists file) files;
    stale = lib.filter (file: (manifest.${relative cfg.root file}.${reader} or null) != fingerprint) files;
    show = lib.concatMapStringsSep ", " (file: "secrets/${relative cfg.root file}");

    problem =
      if !builtins.pathExists pub
      then "${reader} has no age identity: run `just host-enrol ${dirOf reader}`, then `just secret-rekey`."
      else if missing != []
      then "declared for ${reader} but never written: ${show missing}. Pipe each value to `just secret-write <path>`, or `just secret-rotate <path>` where it declares `generate`."
      else if stale != []
      then "not encrypted to ${reader}: ${show stale}. Run `just secret-rekey`."
      else null;

    line = name: secret:
      lib.concatStringsSep "|" [
        name
        # Interpolated: that is what copies the ciphertext into the store.
        "${secret.file}"
        (
          if secret.path == "${cfg.dir}/${name}"
          then "-"
          else secret.path
        )
        secret.mode
        (secret.owner or "-")
        (secret.group or "-")
      ];
  in
    lib.throwIf (problem != null) "age secrets: ${problem}"
    (pkgs.writeText "age-secrets" (lib.concatLines (lib.mapAttrsToList line cfg.secrets)));

  # `run "install"`, `run "chown"`: the _install.sh command line for one half. Bind
  # `run pkgs reader cfg` once and call that: the table is then built once.
  run = pkgs: reader: cfg: let
    exe = lib.getExe (installer pkgs);
    secretsTable = table pkgs reader cfg;
  in
    # dir in double quotes: the user half's holds a variable for the shell to expand.
    command: ''${exe} ${command} ${secretsTable} ${lib.escapeShellArg cfg.identity} "${cfg.dir}"'';
}
