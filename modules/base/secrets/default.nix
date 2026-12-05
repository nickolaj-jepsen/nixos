# Secrets are plain age files: each secrets/**/*.age is encrypted straight to the
# masters (secrets/masters/*.pub) and to every host scope that declares it, and
# decrypted on the host with an identity that never leaves it. A scope is one
# recipient: <host>/system (root, activation) or <host>/user (home-manager).
# pkgs/age-secrets (`just secret-*`, `just host-enrol`) writes the files and
# secrets/manifest.json, which records who each file is encrypted to: age
# stanzas are anonymous, so the checks below can only know from there.
{
  config,
  inputs,
  lib,
  ...
}: let
  secretsRoot = ../../../secrets;

  relative = root: file: lib.removePrefix "./" (lib.path.removePrefix root file);

  # Same as fingerprint() in pkgs/age-secrets/age_secrets.py.
  fingerprint = recipient: builtins.substring 0 16 (builtins.hashString "sha256" recipient);
  readRecipient = file:
    lib.findFirst (line: line != "" && !lib.hasPrefix "#" line) ""
    (map lib.trim (lib.splitString "\n" (builtins.readFile file)));

  secretType = {
    dir,
    extraOptions ? (_: {}),
  }:
    lib.types.submodule ({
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
              Makes the secret one this repo invents: `just secret-rekey` creates the file
              from this template when it is missing and `just secret-rotate` replaces it.
              {password} is 48 random letters and digits, {passphrase} six typeable groups.
            '';
          };
        }
        // extraOptions config;
    });

  # Why a scope's secrets cannot be built, each with the command that fixes it.
  problems = {
    root,
    hostname,
    scope,
    secrets,
  }: let
    encryptedTo =
      if builtins.pathExists (root + "/manifest.json")
      then builtins.fromJSON (builtins.readFile (root + "/manifest.json"))
      else {};
    label = "${hostname}/${scope}";
    pub = root + "/hosts/${hostname}/${scope}.pub";
    enrolled = builtins.pathExists pub;
    files = lib.unique (lib.mapAttrsToList (_: s: s.file) secrets);
    inside = lib.filter (lib.path.hasPrefix root) files;
    missing = lib.filter (f: !builtins.pathExists f) inside;
    stale = lib.filter (f: builtins.pathExists f && (encryptedTo.${relative root f}.${label} or null) != fingerprint (readRecipient pub)) inside;
    show = lib.concatMapStringsSep ", " (f: "secrets/${relative root f}");
  in
    lib.optional (lib.any (name: builtins.match "[A-Za-z0-9._-]+" name == null) (lib.attrNames secrets))
    "age.secrets names are file names: letters, digits, dot, dash and underscore only."
    ++ lib.optional (inside != files) "age.secrets.<name>.file must point under secrets/."
    ++ lib.optional (!enrolled) "${label} has no age identity (secrets/hosts/${hostname}/${scope}.pub): run `just host-enrol ${hostname}`, then `just secret-rekey`."
    ++ lib.optional (missing != []) "Declared for ${label} but never written: ${show missing}. Pipe each value to `just secret-write <path>`; `just secret-rekey` creates the ones that declare `generate`."
    ++ lib.optional (enrolled && stale != []) "Not encrypted to ${label}: ${show stale}. Run `just secret-rekey`.";

  installer = pkgs:
    pkgs.writeShellApplication {
      name = "age-secrets-install";
      runtimeInputs = [pkgs.age pkgs.coreutils pkgs.gnugrep] ++ lib.optional pkgs.stdenv.hostPlatform.isLinux pkgs.util-linux;
      text = builtins.readFile ./_install.sh;
    };

  # What _install.sh reads. Building it is where a scope's problems surface, not `assertions`:
  # home-manager hands out no config at all while one fails, and secretsPlan below must stay
  # readable exactly then.
  manifest = pkgs: {
    dir,
    secrets,
    scope,
  }: let
    found = problems scope;
  in
    lib.throwIf (found != []) "age secrets:\n${lib.concatMapStrings (p: "- ${p}\n") found}"
    (pkgs.writeText "age-secrets" (lib.concatStrings (lib.mapAttrsToList (name: s:
      lib.concatStringsSep "|" [
        name
        # Interpolated: that is what puts the ciphertext in the store and the closure.
        "${s.file}"
        (
          if s.path == "${dir}/${name}"
          then "-"
          else s.path
        )
        s.mode
        (s.owner or "-")
        (s.group or "-")
      ]
      + "\n")
    secrets)));

  plan = secrets:
    lib.mapAttrsToList (_: s: {
      file = relative secretsRoot s.file;
      inherit (s) generate;
    })
    secrets;
in {
  # Boots a VM through the activation path below, on fixtures: `nix build .#checks.x86_64-linux.age-secrets`.
  perSystem = {
    pkgs,
    system,
    ...
  }:
    lib.optionalAttrs (system == "x86_64-linux") {
      checks.age-secrets = import ./_test {
        inherit pkgs inputs;
        inherit (config.flake) modules;
      };
    };

  # What pkgs/age-secrets reads to know who must be able to decrypt what.
  flake.secretsPlan = lib.mapAttrs (_: meta: let
    c = lib.getAttrFromPath (lib.splitString "." meta.config) config.flake;
    scope = cfg: {
      inherit (cfg) identity;
      secrets = plan cfg.secrets;
    };
  in
    {
      inherit (meta) class;
      inherit (c.fireproof) username;
    }
    // (
      if meta.class == "home"
      then {user = scope c.age;}
      else
        {user = scope c.home-manager.users.${c.fireproof.username}.age;}
        // lib.optionalAttrs (meta.class == "nixos") {system = scope c.age;}
    ))
  config.flake.hostMeta;

  flake.modules.nixos.secrets = {
    config,
    pkgs,
    ...
  }: let
    cfg = config.age;
    inherit (config.fireproof) hostname username;
    table = manifest pkgs {
      inherit (cfg) dir secrets;
      scope = {
        inherit hostname;
        scope = "system";
        inherit (cfg) root secrets;
      };
    };
    run = command: "${lib.getExe (installer pkgs)} ${command} ${table} ${cfg.identity} ${cfg.dir}";
    restarted = lib.unique (lib.concatMap (s: s.restartServices) (lib.attrValues cfg.secrets));
  in {
    options.age = {
      identity = lib.mkOption {
        type = lib.types.str;
        default = "/etc/age/system.identity";
        description = "Root's age identity; `just host-enrol` creates it.";
      };
      root = lib.mkOption {
        type = lib.types.path;
        default = secretsRoot;
        internal = true;
        description = "The tree holding the encrypted files, hosts/<host>/<scope>.pub and manifest.json; the VM test points it at fixtures.";
      };
      dir = lib.mkOption {
        type = lib.types.str;
        default = "/run/secrets";
        readOnly = true;
      };
      secrets = lib.mkOption {
        default = {};
        type = lib.types.attrsOf (secretType {
          inherit (cfg) dir;
          extraOptions = secret: {
            owner = lib.mkOption {
              type = lib.types.str;
              default = "0";
            };
            group = lib.mkOption {
              type = lib.types.str;
              default = config.users.users.${secret.owner}.group or "0";
            };
            restartServices = lib.mkOption {
              type = lib.types.listOf lib.types.str;
              default = [];
              example = ["navidrome"];
              description = "Services a switch restarts when the file changed (a rekey counts): the plaintext path stays the same, so nothing else would.";
            };
          };
        });
      };
    };

    config = {
      assertions = [
        {
          # Both create users from a unit, long after the activation scripts below have run.
          assertion = !(config.systemd.sysusers.enable || config.services.userborn.enable);
          message = "age secrets are decrypted from activation scripts, ordered around the `users` script; sysusers and userborn replace it.";
        }
        {
          # The trigger below would otherwise conjure an empty unit out of a typo.
          assertion = lib.all (name: config.systemd.services.${name}.serviceConfig ? ExecStart) restarted;
          message = "age.secrets.<name>.restartServices names no service of this host: ${lib.concatStringsSep ", " (lib.filter (name: !(config.systemd.services.${name}.serviceConfig ? ExecStart)) restarted)}";
        }
      ];

      systemd.services = lib.mkMerge (lib.mapAttrsToList (_: secret:
        lib.genAttrs secret.restartServices (_: {restartTriggers = ["${secret.file}"];}))
      cfg.secrets);

      system.activationScripts = {
        ageSecretsInstall = {
          deps = ["specialfs"];
          text = run "install";
        };
        # hashedPasswordFile is read while the users are created.
        users.deps = ["ageSecretsInstall"];
        # The script to depend on for a decrypted, correctly owned secret.
        ageSecrets = {
          deps = ["ageSecretsInstall" "users" "groups"];
          text = ''
            ${run "chown"}
            # The home-manager half's identity. It sits in /etc so an installer can place it before the home exists.
            if [ -e /etc/age/user.identity ]; then chown ${username} /etc/age/user.identity; fi
          '';
        };
      };
    };
  };

  # nix-darwin has no system secrets: when agenix went, its only one was the SSH key.
  # Declared so a leaf shared with nixos fails here instead of on a missing option.
  flake.modules.darwin.secrets = {config, ...}: {
    options.age.secrets = lib.mkOption {
      default = {};
      type = lib.types.attrsOf lib.types.anything;
    };
    config.assertions = [
      {
        assertion = config.age.secrets == {};
        message = "System secrets are not wired up on darwin: declare ${lib.concatStringsSep ", " (lib.attrNames config.age.secrets)} in a home-manager half.";
      }
    ];
  };

  # Decrypts as the user, with no osConfig bridge: its scope comes from the `hostname` fact.
  flake.modules.homeManager.secrets = {
    config,
    pkgs,
    ...
  }: let
    cfg = config.age;
    inherit (pkgs.stdenv.hostPlatform) isDarwin isLinux;
    # Expanded by the shell that reads it, so not usable where nothing expands (ssh_config, ExecStart): set `path` there.
    runtimeDir =
      if isDarwin
      then "$(getconf DARWIN_USER_TEMP_DIR)"
      else "\${XDG_RUNTIME_DIR}";
    table = manifest pkgs {
      inherit (cfg) dir secrets;
      scope = {
        inherit (config.fireproof) hostname;
        scope = "user";
        inherit (cfg) root secrets;
      };
    };
    install = ''${lib.getExe (installer pkgs)} install ${table} ${lib.escapeShellArg cfg.identity} "${cfg.dir}"'';
    start = pkgs.writeShellScript "age-secrets-user" (
      if isDarwin
      # Exits 0 whatever happened: KeepAlive below is for a store that is not mounted yet, not for a secret that will never decrypt.
      then ''
        ${install} || true
      ''
      else ''
        : "''${XDG_RUNTIME_DIR:=/run/user/$(id -u)}"
        exec ${install}
      ''
    );
  in {
    options.age = {
      identity = lib.mkOption {
        type = lib.types.str;
        # A NixOS host's root half hands this file to the user; elsewhere there is no root half.
        default =
          if isDarwin
          then "${config.xdg.configHome}/age/identity"
          else "/etc/age/user.identity";
        description = "The user's age identity; `just host-enrol` creates it.";
      };
      root = lib.mkOption {
        type = lib.types.path;
        default = secretsRoot;
        internal = true;
        description = "The tree holding the encrypted files, hosts/<host>/<scope>.pub and manifest.json; the VM test points it at fixtures.";
      };
      dir = lib.mkOption {
        type = lib.types.str;
        default = "${runtimeDir}/secrets";
        readOnly = true;
      };
      secrets = lib.mkOption {
        default = {};
        type = lib.types.attrsOf (secretType {inherit (cfg) dir;});
      };
    };

    config = {
      systemd.user.services.age-secrets = lib.mkIf (isLinux && cfg.secrets != {}) {
        Unit.Description = "Decrypt age secrets";
        Service = {
          Type = "oneshot";
          ExecStart = start;
        };
        Install.WantedBy = ["default.target"];
      };

      launchd.agents.age-secrets = lib.mkIf (isDarwin && cfg.secrets != {}) {
        enable = true;
        config = {
          ProgramArguments = ["${start}"];
          RunAtLoad = true;
          KeepAlive.SuccessfulExit = false;
          ProcessType = "Background";
          StandardOutPath = "${config.home.homeDirectory}/Library/Logs/age-secrets/stdout";
          StandardErrorPath = "${config.home.homeDirectory}/Library/Logs/age-secrets/stderr";
        };
      };
    };
  };
}
