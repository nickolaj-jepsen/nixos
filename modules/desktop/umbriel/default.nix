{fpLib, ...}: {
  flake.modules.nixos.umbriel = {
    config,
    lib,
    pkgs,
    ...
  }: {
    # Its package ships start-umbriel: login environment in, umbriel.service in session.slice,
    # umbriel-shutdown.target on exit. The module registers it with the greeter.
    config = lib.mkIf config.fireproof.desktop.enable {
      programs.umbriel.enable = true;
      # niri-dynamic-workspaces creates umbriel workspaces by rewriting a per-session include
      # (NDW_UMBRIEL_INCLUDE) and reloading. umbriel and everything it spawns inherit the path;
      # the runtime directory, and with it the workspaces, goes when the session ends.
      systemd.user.services.umbriel = {
        environment.NDW_UMBRIEL_INCLUDE = fpLib.ndwUmbrielInclude.path;
        serviceConfig = {
          RuntimeDirectory = fpLib.ndwUmbrielInclude.runtimeDirectory;
          ExecStartPre = "${pkgs.coreutils}/bin/touch ${fpLib.ndwUmbrielInclude.path}";
        };
      };
      # Umbriel leaves the power key to logind, whose default is poweroff.
      services.logind.settings.Login.HandlePowerKey = "suspend";
      xdg.portal = {
        enable = true;
        xdgOpenUsePortal = true;
        # The "gtk" below; nixpkgs' umbriel module adds only umbriel's own portal.
        extraPortals = [pkgs.xdg-desktop-portal-gtk];
        # This file outranks the umbriel-portals.conf umbriel's portal ships, so restate its default.
        config.umbriel = {
          default = ["umbriel" "gtk"];
          "org.freedesktop.impl.portal.FileChooser" = ["luciole" "gtk"];
          "org.freedesktop.impl.portal.Secret" = "gnome-keyring";
        };
      };
    };
  };
}
