# The user half: a user service decrypts at login, as the user.
# On every host, NixOS or not: it reads nothing from the system configuration.
# See default.nix for the whole picture.
{lib, ...}: let
  secrets = import ./_lib.nix {inherit lib;};
in {
  flake.modules.homeManager.secrets = {
    config,
    pkgs,
    ...
  }: let
    cfg = config.age;
    inherit (pkgs.stdenv.hostPlatform) isDarwin isLinux;
    # Where the secrets directory goes: gone with the session, and on Linux a tmpfs.
    runtimeParent =
      if isDarwin
      then "$(getconf DARWIN_USER_TEMP_DIR)"
      else "$XDG_RUNTIME_DIR";
    ln = lib.getExe' pkgs.coreutils "ln";
    install = pkgs.writeShellScript "age-secrets-user" ''
      set -eu
      parent="${runtimeParent}"
      # macOS answers with a trailing slash.
      runtime="''${parent%/}/secrets"
      mkdir -p "$runtime" ${lib.escapeShellArg (dirOf cfg.dir)}
      # -T: fails on a real directory at cfg.dir, where the plaintext would land on disk.
      ${ln} -sfnT "$runtime" ${lib.escapeShellArg cfg.dir}
      exec ${secrets.run pkgs "${config.fireproof.hostname}/user" cfg "install"}
    '';
  in {
    options.age = secrets.options {
      # Where no system half exists. On NixOS, nixos.nix points this at the file it hands the user.
      identity = "${config.xdg.configHome}/age/identity";
      # A link into the runtime directory: a path with nothing to expand, which ssh_config, JSON and
      # ExecStart can hold as it is, for plaintext that never touches the disk.
      dir = "${config.xdg.configHome}/age/secrets";
      recipient = secrets.recipientFile config.fireproof.hostname "user";
    };

    config = lib.mkIf (cfg.secrets != {}) {
      systemd.user.services.age-secrets = lib.mkIf isLinux {
        Unit.Description = "Decrypt age secrets";
        Service = {
          Type = "oneshot";
          # Stays active, so a switch reruns it only when ExecStart changes (the set of secrets did),
          # not on every switch as an inactive unit wanted by default.target.
          RemainAfterExit = true;
          ExecStart = "${install}";
        };
        Install.WantedBy = ["default.target"];
      };

      launchd.agents.age-secrets = lib.mkIf isDarwin {
        enable = true;
        config = {
          # Exits 0 whatever happened: KeepAlive is for a store that is not mounted yet, not for a secret that will never decrypt.
          ProgramArguments = ["${pkgs.writeShellScript "age-secrets-user-agent" "${install} || true"}"];
          RunAtLoad = true;
          KeepAlive.SuccessfulExit = false;
          ProcessType = "Background";
          StandardOutPath = "${config.home.homeDirectory}/Library/Logs/age-secrets.out.log";
          StandardErrorPath = "${config.home.homeDirectory}/Library/Logs/age-secrets.err.log";
        };
      };
    };
  };
}
