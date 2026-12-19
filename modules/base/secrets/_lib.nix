# What the system half (nixos.nix) and the user half (home-manager.nix) share.
{lib}: rec {
  # Who each .age file is encrypted to now, keyed by the file's sha256; _cli writes it.
  manifestFile = ./manifest.json;
  # <name>.pub reads everything; <name>.identity is the YubiKey stub that decrypts with it.
  mastersDir = ./masters;
  # The recipient of one half (system or user) of a host; `just secret enrol` writes it.
  recipientFile = host: half: ../../../hosts + "/${host}/keys/age-${half}.pub";

  # A path as _cli names it: relative to the repository root.
  relative = file: lib.removePrefix "./" (lib.path.removePrefix ../../.. file);

  # The age.* options of one half. `perSecret` adds what only the system half has.
  options = {
    identity,
    dir,
    recipient,
    perSecret ? (_: {}),
  }: {
    identity = lib.mkOption {
      type = lib.types.str;
      default = identity;
      description = "The age identity this half decrypts with; `just secret enrol` creates it.";
    };
    dir = lib.mkOption {
      type = lib.types.str;
      default = dir;
      readOnly = true;
      description = "Where the plaintext appears, one file per secret.";
    };
    recipientFile = lib.mkOption {
      type = lib.types.path;
      default = recipient;
      internal = true;
      description = "The public half of `identity`; the VM test points it at a fixture.";
    };
    manifestFile = lib.mkOption {
      type = lib.types.path;
      default = manifestFile;
      internal = true;
      description = "Who each file is encrypted to; the VM test points it at a fixture.";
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
              description = "The encrypted file.";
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
            # What `just secret list` prints: the catalogue of every secret is these four.
            description = lib.mkOption {
              type = lib.types.str;
              example = "Backblaze B2 application key";
              description = "What the secret is. Required: nothing is declared without saying what it holds.";
            };
            issuer = lib.mkOption {
              type = lib.types.nullOr lib.types.str;
              default = null;
              example = "Backblaze";
              description = "Who mints a new value: a service, a person, or in-house. null where nobody has found out.";
            };
            roll = lib.mkOption {
              type = lib.types.nullOr (lib.types.enum ["auto" "scriptable" "manual"]);
              default = null;
              description = ''
                The least work a new value takes. auto: a random value this repo invents (`generate` makes
                `just secret rotate` do it). scriptable: the issuer has a CLI or API that mints and revokes.
                manual: a web console, or another person.
              '';
            };
            flags = lib.mkOption {
              type = lib.types.listOf (lib.types.enum ["stateful" "shared" "disclosure"]);
              default = [];
              description = ''
                stateful: a new value changes or strands stored data. shared: rolling it needs someone else.
                disclosure: not a credential, so a new value cannot undo a leak.
              '';
            };
            generate = lib.mkOption {
              type = lib.types.nullOr lib.types.str;
              default = null;
              example = "[admins]\nadmin = {password}\n";
              description = ''
                Makes the secret one this repo invents: `just secret rotate` writes the file
                from this template, the first time and every time after.
                {password} is 48 random letters and digits; {key32} is 32, for keys of exactly that many bytes.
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
  # the manifest, which _cli writes.
  #
  # A throw, not `assertions`: home-manager hands out no config at all while an assertion
  # fails, and secretsPlan must stay readable exactly then, to fix it.
  table = pkgs: reader: cfg: let
    pub = cfg.recipientFile;
    # Same as read_recipient() + fingerprint() in _cli/age_secrets.py.
    recipient = lib.findFirst (l: l != "" && !(lib.hasPrefix "#" l)) (throw "${toString pub} holds no recipient") (map lib.trim (lib.splitString "\n" (builtins.readFile pub)));
    fingerprint = builtins.substring 0 16 (builtins.hashString "sha256" recipient);
    manifest = lib.optionalAttrs (builtins.pathExists cfg.manifestFile) (lib.importJSON cfg.manifestFile);

    missing = lib.filterAttrs (_: secret: !builtins.pathExists secret.file) cfg.secrets;
    # Keyed by content, so a file that moves or is renamed needs no rekey.
    stale = lib.filterAttrs (_: secret: (manifest.${builtins.hashFile "sha256" secret.file}.readers.${reader} or null) != fingerprint) cfg.secrets;
    show = found: lib.concatStringsSep ", " (lib.attrNames found);

    problem =
      if !builtins.pathExists pub
      then "${reader} has no age identity: run `just secret enrol ${dirOf reader}`, then `just secret rekey`."
      else if missing != {}
      then "declared for ${reader} but never written: ${show missing}. Pipe each value to `just secret set <name>`, or `just secret rotate <name>` where it declares `generate`."
      else if stale != {}
      then "not encrypted to ${reader}: ${show stale}. Run `just secret rekey`."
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
    # The seq makes a declaration without a description fail the build, not only `just secret list`.
    lib.throwIf (problem != null) "age secrets: ${problem}"
    (builtins.deepSeq (lib.mapAttrsToList (_: secret: secret.description) cfg.secrets)
      (pkgs.writeText "age-secrets" (lib.concatLines (lib.mapAttrsToList line cfg.secrets))));

  # `run "install"`, `run "chown"`: the _install.sh command line for one half. Bind
  # `run pkgs reader cfg` once and call that: the table is then built once.
  run = pkgs: reader: cfg: let
    exe = lib.getExe (installer pkgs);
    secretsTable = table pkgs reader cfg;
  in
    command: lib.escapeShellArgs [exe command secretsTable cfg.identity cfg.dir];
}
