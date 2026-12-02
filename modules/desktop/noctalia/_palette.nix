# fireproof.theme.colors as Noctalia's 16 palette roles; the shell derives the *_container steps.
# Shared by the shell (HM) and the greeter (NixOS), which still spells two roles the v4 way.
c: let
  hex = name: "#${c.${name}}";
in rec {
  shell = {
    primary = hex "accent";
    on_primary = hex "whiteAlt";
    secondary = hex "magenta";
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

  greeter =
    removeAttrs shell ["surface_container" "outline_variant"]
    // {
      surface_variant = shell.surface_container;
      outline = shell.outline_variant;
    };
}
