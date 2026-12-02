# fireproof.theme.colors as Noctalia's 16 palette roles; the shell derives the *_container steps.
# Shared by the shell (HM) and the greeter (NixOS), which still spells two roles the v4 way.
c: let
  hex = name: "#${c.${name}}";
in rec {
  shell = {
    primary = hex "accent";
    on_primary = hex "whiteAlt";
    # The accent again: Noctalia draws focus rings and selections in secondary, DMS in the accent.
    secondary = hex "accent";
    on_secondary = hex "whiteAlt";
    tertiary = hex "cyan";
    on_tertiary = hex "black";
    error = hex "red";
    on_error = hex "whiteAlt";
    surface = hex "bg";
    on_surface = hex "fg";
    on_surface_variant = hex "fgAlt";
    surface_container = hex "bgAlt";
    outline_variant = hex "uiAlt";
    shadow = hex "black";
    # The lightest UI tone, so hover lightens rather than darkens on the near-black surfaces.
    hover = hex "uiAlt";
    on_hover = hex "whiteAlt";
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
