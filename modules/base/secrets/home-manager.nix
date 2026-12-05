# The user half: a user service decrypts into the runtime dir at login, as the user.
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
    # Expanded by the shell that reads it, so not usable where nothing expands (ssh_config, ExecStart): set `path` there.
    runtimeDir =
      if isDarwin
      then "$(getconf DARWIN_USER_TEMP_DIR)"
      else "\${XDG_RUNTIME_DIR}";
    install = ''${lib.getExe (secrets.installer pkgs)} install ${secrets.table pkgs "${config.fireproof.hostname}/user" cfg} ${lib.escapeShellArg cfg.identity} "${cfg.dir}"'';
  in {
    options.age = secrets.options {
      # A NixOS host's system half hands this file to the user; elsewhere there is no system half.
      identity =
        if isDarwin
        then "${config.xdg.configHome}/age/identity"
        else "/etc/age/user.identity";
      dir = "${runtimeDir}/secrets";
    };

    config = lib.mkIf (cfg.secrets != {}) {
      systemd.user.services.age-secrets = lib.mkIf isLinux {
        Unit.Description = "Decrypt age secrets";
        Service = {
          Type = "oneshot";
          ExecStart = pkgs.writeShellScript "age-secrets-user" ''
            : "''${XDG_RUNTIME_DIR:=/run/user/$(id -u)}"
            exec ${install}
          '';
        };
        Install.WantedBy = ["default.target"];
      };

      launchd.agents.age-secrets = lib.mkIf isDarwin {
        enable = true;
        config = {
          # Exits 0 whatever happened: KeepAlive is for a store that is not mounted yet, not for a secret that will never decrypt.
          ProgramArguments = ["${pkgs.writeShellScript "age-secrets-user" "${install} || true"}"];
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
