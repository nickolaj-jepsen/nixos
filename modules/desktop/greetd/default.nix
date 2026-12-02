{inputs, ...}: {
  flake.modules.nixos.greetd = {
    config,
    lib,
    pkgs,
    ...
  }: let
    autologin = pkgs.writers.writePython3Bin "greetd-autologin" {} (builtins.readFile ./autologin.py);
    always = config.fireproof.desktop.autologin.enable;
    greeterOnly = config.fireproof.desktop.alwaysGreeter.enable;
    palette = import ../noctalia/_palette.nix config.fireproof.theme.colors;
    system = pkgs.stdenv.hostPlatform.system;
    inherit (inputs.walldye.packages.${system}.default) mkWallpaper;

    # The session's outputs, so the handover to the session's compositor changes no mode.
    monitors = lib.filter (m: m.name != null && m.enable) config.fireproof.monitors;
    perOutput = f: lib.concatMapStringsSep "; " (m: "${m.name}:${f m}") monitors;
    portrait = m: m.transform != null && lib.mod m.transform 2 == 1;
    wallpaper = width: height: {
      path = toString (mkWallpaper {
        slug = "dither-moon";
        inherit width height;
      });
      fill_mode = "crop";
    };

    # What the greeter module would set as default_session.command, which autologin.py runs
    # only when PAM can't sign in silently.
    greeter = [
      (lib.getExe' pkgs.coreutils "env")
      "XDG_DATA_DIRS=${config.services.displayManager.sessionData.desktops}/share"
      "${config.services.displayManager.noctalia-greeter.package}/bin/noctalia-greeter-session"
      "--"
    ];
  in {
    imports = [inputs.noctalia-greeter.nixosModules.default];

    config = lib.mkIf config.fireproof.desktop.enable {
      services.displayManager.noctalia-greeter = {
        enable = true;
        # Noctalia's appearance sync pushes a wallpaper picked in the GUI without a password.
        passwordless-sync-users = [config.fireproof.username];
        settings = {
          session.default = "niri";
          user.default = config.fireproof.username;
          appearance = {
            # A complete palette here wins over the one the shell syncs.
            scheme = "Synced";
            palette = palette.greeter;
            theme_mode = "dark";
            font_family = "Inter Variable";
            wallpaper = wallpaper 3840 2160;
            wallpapers =
              lib.listToAttrs (map (m: lib.nameValuePair m.name (wallpaper 2160 3840))
                (lib.filter portrait monitors));
          };
          output =
            lib.optionalAttrs (monitors != []) {
              layout = perOutput (m: "${toString m.position.x},${toString m.position.y}");
              transforms = perOutput (m:
                if m.transform == null || m.transform == 0
                then "normal"
                else toString (m.transform * 90));
              scales = perOutput (m: toString m.scale);
            }
            // lib.optionalAttrs (monitors != [] && lib.all (m: m.refreshRateNiri != null) monitors) {
              # Nominal rates; the greeter matches fractional modes within 1 Hz.
              refresh_rate = perOutput (m: toString (builtins.floor (m.refreshRateNiri + 0.5)));
            };
          cursor = {
            theme = "Adwaita";
            size = 24;
            path = "${pkgs.adwaita-icon-theme}/share/icons";
          };
          keyboard = {
            layout = "eu";
            numlock = true;
          };
        };
      };

      services.greetd = {
        enable = true;
        settings = {
          # Skips the greeter only when PAM signs in silently with the typed LUKS passphrase; a
          # TPM unlock caches none, so those hosts (and mismatched passwords) still get a prompt.
          # With autologin PAM always signs in silently, so the greeter only catches IPC failures.
          # alwaysGreeter skips autologin.py, so every sign-in picks a session.
          default_session.command = lib.escapeShellArgs (
            lib.optionals (!greeterOnly) [
              (lib.getExe autologin)
              config.fireproof.username
              (lib.getExe' config.programs.niri.package "niri-session")
              "--"
            ]
            ++ greeter
          );
        };
      };

      assertions = [
        {
          assertion = !(always && greeterOnly);
          message = "fireproof.desktop.autologin and alwaysGreeter contradict each other; enable one.";
        }
      ];

      # With alwaysGreeter the cached LUKS passphrase must stay out: try_first_pass would accept
      # it and sign in before the greeter's prompt. The typed password still unlocks the keyring.
      security.pam.services.greetd.rules.auth = lib.mkIf (!greeterOnly) {
        # systemd-cryptsetup keeps a typed passphrase in root's keyring for 2.5 min; use it as
        # the login password, which also unlocks gnome-keyring. No-op when nothing is cached.
        systemd_loadkey = {
          order = config.security.pam.services.greetd.rules.auth.unix-early.order - 10;
          control = "optional";
          modulePath = "${config.systemd.package}/lib/security/pam_systemd_loadkey.so";
        };
        # unix-early otherwise always prompts, ignoring the loaded authtok; with autologin it
        # must not prompt at all.
        unix-early.settings = {
          try_first_pass = !always;
          use_first_pass = always;
        };
        # After gnome_keyring has stashed any cached passphrase, so the keyring still unlocks.
        autologin = lib.mkIf always {
          order = config.security.pam.services.greetd.rules.auth.gnome_keyring.order + 10;
          control = "sufficient";
          modulePath = "${config.security.pam.package}/lib/security/pam_succeed_if.so";
          args = ["quiet" "user" "=" config.fireproof.username];
        };
      };

      # Activate HM at login instead of a boot unit ordered before systemd-user-sessions,
      # which held the greeter ~5 s re-linking an unchanged generation. Switches still reactivate.
      home-manager.startAsUserService = true;
    };
  };
}
