# fireproof.theme as Noctalia's 16 palette roles; the shell derives the *_container steps.
# Shared by the shell (HM) and the greeter (NixOS), which still spells two roles the v4 way.
{
  colors,
  roles,
  ...
}: let
  hex = name: "#${colors.${name}}";
  role = name: "#${roles.${name}}";
in rec {
  shell = {
    primary = role "accent";
    on_primary = role "textOnAccent";
    # The accent again: Noctalia draws focus rings and selections in secondary, DMS in the accent.
    secondary = role "accent";
    on_secondary = role "textOnAccent";
    tertiary = hex "cyan";
    on_tertiary = hex "black";
    error = role "danger";
    # Black, as on the accent: white on this red is too faint.
    on_error = role "textOnAccent";
    surface = role "bg";
    on_surface = role "text";
    on_surface_variant = role "textSoft";
    surface_container = role "bgRaised";
    outline_variant = role "rule";
    shadow = hex "black";
    # The lightest UI tone, so hover lightens rather than darkens on the near-black surfaces.
    hover = role "bgFillStrong";
    on_hover = role "textStrong";
  };

  # Required, though the docs call it optional: without it the shell rejects the whole palette
  # ("not found or invalid") and falls back to its builtin one.
  terminal = let
    ansi = suffix: {
      black = hex "black";
      red = hex "red${suffix}";
      green = hex "green${suffix}";
      yellow = hex "yellow${suffix}";
      blue = hex "blue${suffix}";
      magenta = hex "magenta${suffix}";
      cyan = hex "cyan${suffix}";
      white = hex "fgAlt";
    };
  in {
    background = hex "bg";
    foreground = hex "fg";
    cursor = hex "fg";
    cursor_text = hex "bg";
    selection_bg = hex "ui";
    selection_fg = hex "fg";
    normal = ansi "Alt";
    bright =
      ansi ""
      // {
        black = hex "muted";
        white = hex "whiteAlt";
      };
  };

  greeter =
    removeAttrs shell ["surface_container" "outline_variant"]
    // {
      surface_variant = shell.surface_container;
      outline = shell.outline_variant;
    };
}
