{fpLib, ...}: {
  flake.modules.nixos.gtk = {
    config,
    lib,
    ...
  }: {
    config = lib.mkMerge [
      # The HM half's dconf settings need the service.
      (lib.mkIf config.fireproof.gui.enable {programs.dconf.enable = true;})
      (lib.mkIf config.fireproof.desktop.enable {
        programs = {
          seahorse.enable = true;
          evince.enable = true;
        };
      })
    ];
  };
  flake.modules.homeManager.gtk = {
    config,
    lib,
    pkgs,
    ...
  }: let
    c = config.fireproof.theme.colors;
    r = config.fireproof.theme.roles;

    themeCss = ''
      @define-color bg #${c.bg};
      @define-color bg-alt #${c.bgAlt};
      @define-color fg #${c.fg};
      @define-color fg-alt #${c.fgAlt};
      @define-color muted #${c.muted};
      @define-color ui #${c.ui};
      @define-color ui-alt #${c.uiAlt};
      @define-color black #${c.black};
      @define-color accent #${c.accent};
      @define-color red #${c.red};
      @define-color red-alt #${c.redAlt};
      @define-color orange #${c.orange};
      @define-color orange-alt #${c.orangeAlt};
      @define-color yellow #${c.yellow};
      @define-color yellow-alt #${c.yellowAlt};
      @define-color green #${c.green};
      @define-color green-alt #${c.greenAlt};
      @define-color cyan #${c.cyan};
      @define-color cyan-alt #${c.cyanAlt};
      @define-color blue #${c.blue};
      @define-color blue-alt #${c.blueAlt};
      @define-color purple #${c.purple};
      @define-color purple-alt #${c.purpleAlt};
      @define-color magenta #${c.magenta};
      @define-color magenta-alt #${c.magentaAlt};
      @define-color white #${c.white};
      @define-color white-alt #${c.whiteAlt};

      /* Roles: what a color is for */
      @define-color text-on-accent #${r.textOnAccent};
      @define-color success #${r.success};
      @define-color warning #${r.warning};
      @define-color danger #${r.danger};

      /* Adwaita stuff */
      @define-color accent_color @accent;
      @define-color accent_bg_color @accent;
      @define-color accent_fg_color @text-on-accent;

      @define-color window_bg_color @bg;
      @define-color window_fg_color @fg;

      @define-color headerbar_bg_color @bg-alt;
      @define-color headerbar_fg_color @fg;

      @define-color popover_bg_color @bg-alt;
      @define-color popover_fg_color @fg;

      @define-color dialog_bg_color @popover_bg_color;
      @define-color dialog_fg_color @popover_fg_color;

      @define-color sidebar_bg_color @bg-alt;
      @define-color sidebar_fg_color @fg;
      @define-color sidebar_backdrop_color @bg-alt;
      @define-color sidebar_shade_color rgba(0, 0, 0, 0.25);
      @define-color sidebar_border_color rgba(0, 0, 0, 0.36);

      @define-color secondary_sidebar_bg_color @sidebar_backdrop_color;
      @define-color secondary_sidebar_fg_color @fg;
      @define-color secondary_sidebar_backdrop_color @sidebar_backdrop_color;
      @define-color secondary_sidebar_shade_color @sidebar_shade_color;
      @define-color secondary_sidebar_border_color @sidebar_border_color;

      @define-color view_bg_color @bg;
      @define-color view_fg_color @fg;

      @define-color card_bg_color @bg-alt;
      @define-color card_fg_color @fg;

      @define-color thumbnail_bg_color @bg-alt;
      @define-color thumbnail_fg_color @fg;

      @define-color warning_bg_color @warning;
      @define-color warning_fg_color @text-on-accent;
      @define-color warning_color @warning;
      @define-color error_bg_color @danger;
      @define-color error_fg_color @text-on-accent;
      @define-color error_color @danger;
      @define-color success_bg_color @success;
      @define-color success_fg_color @text-on-accent;
      @define-color success_color @success;
      @define-color destructive_bg_color @danger;
      @define-color destructive_fg_color @text-on-accent;
      @define-color destructive_color @danger;
    '';
  in {
    config = lib.mkIf (config.fireproof.gui.enable && pkgs.stdenv.hostPlatform.isLinux) {
      home.pointerCursor =
        fpLib.mkCursor pkgs
        // {
          enable = true;
          gtk.enable = true;
        };

      gtk = {
        enable = true;
        theme = {
          name = "adw-gtk3-dark";
          package = pkgs.adw-gtk3;
        };
        iconTheme = {
          name = "Qogir-dark";
          package = pkgs.qogir-icon-theme;
        };

        gtk3.extraConfig = {gtk-application-prefer-dark-theme = true;};
        gtk3.extraCss = themeCss;

        # adw-gtk3 only ships a GTK3 theme; GTK4 apps use libadwaita.
        gtk4.theme = null;
        gtk4.extraConfig = {gtk-application-prefer-dark-theme = true;};
        gtk4.extraCss = themeCss;
      };
      dconf = {
        enable = true;
        settings."org/gnome/desktop/interface" = {
          color-scheme = "prefer-dark";
          # libadwaita 1.6+/GNOME 47 reads a runtime accent from this key. It
          # only accepts named accents (not arbitrary hex), so "orange" is the
          # closest to coral; the @define-color CSS above remains authoritative
          # for apps that honor it — this just covers settings-key-only apps.
          accent-color = "orange";
        };
      };
    };
  };
}
