{inputs, ...}: {
  flake.modules.homeManager.proofread = {
    config,
    lib,
    pkgs,
    ...
  }: {
    imports = [inputs.proofread.homeModules.default];

    config = lib.mkIf (config.fireproof.gui.enable && config.fireproof.dev.enable && pkgs.stdenv.hostPlatform.isLinux) {
      programs.proofread = {
        enable = true;
        settings = {
          code_font = config.fireproof.theme.font.monoFamily;
          editor = config.fireproof.desktop.editor;
        };
      };
    };
  };
}
