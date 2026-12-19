# Flexoki-inspired (https://stephango.com/flexoki); emitted to both classes so HM can read colors without an osConfig bridge.
let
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
      bg = mkColorOption "1C1B1A" "Primary background color";
      bgAlt = mkColorOption "282726" "Alternative background color";

      fg = mkColorOption "DAD8CE" "Primary foreground/text color";
      fgAlt = mkColorOption "B7B5AC" "Alternative foreground color";

      muted = mkColorOption "878580" "Muted/disabled text color";
      ui = mkColorOption "343331" "UI element background";
      uiAlt = mkColorOption "403E3C" "Alternative UI element background";

      black = mkColorOption "100F0F" "Black (darkest)";
      white = mkColorOption "DAD8CE" "White (same as fg)";
      whiteAlt = mkColorOption "F2F0E5" "Bright white";

      accent = mkColorOption "CF6A4C" "Primary accent color";
      accentContainer = mkColorOption "6B3528" "Dark container tone derived from accent";

      red = mkColorOption "D14D41" "Red (errors, destructive)";
      redAlt = mkColorOption "AF3029" "Dark red";
      orange = mkColorOption "DA702C" "Orange (warnings)";
      orangeAlt = mkColorOption "BC5215" "Dark orange";
      yellow = mkColorOption "D0A215" "Yellow (caution)";
      yellowAlt = mkColorOption "AD8301" "Dark yellow";
      green = mkColorOption "879A39" "Green (success)";
      greenAlt = mkColorOption "66800B" "Dark green";
      cyan = mkColorOption "3AA99F" "Cyan";
      cyanAlt = mkColorOption "24837B" "Dark cyan";
      blue = mkColorOption "4385BE" "Blue (info, links)";
      blueAlt = mkColorOption "205EA6" "Dark blue";
      purple = mkColorOption "8B7EC8" "Purple";
      purpleAlt = mkColorOption "5E409D" "Dark purple";
      magenta = mkColorOption "CE5D97" "Magenta";
      magentaAlt = mkColorOption "A02F6F" "Dark magenta";
    };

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
