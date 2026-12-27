# The colors of the fireproof-design input; emitted to both classes so HM can read them without an osConfig bridge.
{inputs, ...}: let
  design = inputs.fireproof-design.lib.theme.dark;

  themeOptions = {
    config,
    lib,
    pkgs,
    ...
  }: let
    mkColorOption = default: description:
      lib.mkOption {
        type = lib.types.str;
        inherit default description;
        example = default;
      };
  in {
    options.fireproof.theme.colors = {
      bg = mkColorOption design.colors.bg "Primary background color";
      bgAlt = mkColorOption design.colors.bgAlt "Alternative background color";

      fg = mkColorOption design.colors.fg "Primary foreground/text color";
      fgAlt = mkColorOption design.colors.fgAlt "Alternative foreground color";

      muted = mkColorOption design.colors.muted "Muted/disabled text color";
      ui = mkColorOption design.colors.ui "UI element background";
      uiAlt = mkColorOption design.colors.uiAlt "Alternative UI element background";

      black = mkColorOption design.colors.black "Black (darkest)";
      white = mkColorOption design.colors.white "White (same as fg)";
      whiteAlt = mkColorOption design.colors.whiteAlt "Bright white";

      accent = mkColorOption design.colors.accent "Primary accent color";
      accentContainer = mkColorOption design.colors.accentContainer "Dark container tone derived from accent";

      red = mkColorOption design.colors.red "Red (errors, destructive)";
      redAlt = mkColorOption design.colors.redAlt "Dark red";
      orange = mkColorOption design.colors.orange "Orange (warnings)";
      orangeAlt = mkColorOption design.colors.orangeAlt "Dark orange";
      yellow = mkColorOption design.colors.yellow "Yellow (caution)";
      yellowAlt = mkColorOption design.colors.yellowAlt "Dark yellow";
      green = mkColorOption design.colors.green "Green (success)";
      greenAlt = mkColorOption design.colors.greenAlt "Dark green";
      cyan = mkColorOption design.colors.cyan "Cyan";
      cyanAlt = mkColorOption design.colors.cyanAlt "Dark cyan";
      blue = mkColorOption design.colors.blue "Blue (info, links)";
      blueAlt = mkColorOption design.colors.blueAlt "Dark blue";
      purple = mkColorOption design.colors.purple "Purple";
      purpleAlt = mkColorOption design.colors.purpleAlt "Dark purple";
      magenta = mkColorOption design.colors.magenta "Magenta";
      magentaAlt = mkColorOption design.colors.magentaAlt "Dark magenta";
    };

    # Colors by their job rather than their hue. Each is held to 4.5:1 where it is used as text, so
    # `danger` and `info` are lighter than `colors.red` and `colors.blue`. What each one is for:
    # packages/design/docs/color.md in fireproof-design.
    options.fireproof.theme.roles =
      lib.mapAttrs (name: hex: mkColorOption hex "The `${name}` color role") design.roles;

    options.fireproof.theme.syntax =
      lib.mapAttrs (name: hex: mkColorOption hex "Color of `${name}` in highlighted code") design.syntax;

    options.fireproof.theme.ansi = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      readOnly = true;
      default = with config.fireproof.theme.colors; [
        black
        redAlt
        greenAlt
        yellowAlt
        blueAlt
        magentaAlt
        cyanAlt
        fg
        muted
        red
        green
        yellow
        blue
        magenta
        cyan
        whiteAlt
      ];
      description = "The 16 ANSI terminal palette colors (0..15) without leading '#'.";
    };

    options.fireproof.theme.font = {
      package = lib.mkOption {
        type = lib.types.package;
        default = pkgs.openmono-nerd;
        defaultText = lib.literalExpression "pkgs.openmono-nerd";
        description = "Font package providing `family` and `monoFamily`";
      };
      family = lib.mkOption {
        type = lib.types.str;
        default = "OpenMono Nerd";
        description = "Font family for terminals and editors";
      };
      monoFamily = lib.mkOption {
        type = lib.types.str;
        # OpenMono Nerd already gives icons and text the same cell width.
        default = config.fireproof.theme.font.family;
        defaultText = lib.literalExpression "config.fireproof.theme.font.family";
        description = "Fixed-width font family for UIs that need single-cell glyphs";
      };
      regularFile = lib.mkOption {
        type = lib.types.path;
        default = "${config.fireproof.theme.font.package}/share/fonts/truetype/OpenMonoNerd-Regular.ttf";
        defaultText = lib.literalExpression ''"''${config.fireproof.theme.font.package}/share/fonts/truetype/OpenMonoNerd-Regular.ttf"'';
        description = "Regular face of `monoFamily` for consumers that need a font file rather than a family name";
      };
    };
  };
in {
  flake.modules.nixos.theme = themeOptions;
  flake.modules.homeManager.theme = themeOptions;
  # Emitted to darwin too so shared cards' theme options type-check there.
  flake.modules.darwin.theme = themeOptions;
}
