{fpLib, ...}: {
  flake.modules.darwin.vscode = {
    config,
    lib,
    ...
  }: {
    config = lib.mkIf (config.fireproof.desktop.enable && config.fireproof.dev.enable) {
      homebrew.casks = ["visual-studio-code"];
    };
  };

  flake.modules.homeManager.vscode-extensions = {
    config,
    lib,
    pkgs,
    ...
  }: let
    vscodePackage = fpLib.mkDarwinGuiPackage pkgs pkgs.unstable.vscode;
    marketplaceReleases = pkgs.vscode-marketplace-release;
  in {
    config = lib.mkIf (config.fireproof.desktop.enable && config.fireproof.dev.enable) {
      programs.vscode = {
        enable = true;
        mutableExtensionsDir = false;
        package = vscodePackage;
        profiles.default.extensions = with pkgs.unstable.vscode-extensions; [
          # Remote
          ms-vscode-remote.remote-ssh

          # Editor
          mkhl.direnv
          usernamehw.errorlens

          # AI
          marketplaceReleases.anthropic.claude-code

          # Git(hub)
          github.vscode-pull-request-github
          github.vscode-github-actions

          # Python
          marketplaceReleases.meta.pyrefly
          charliermarsh.ruff

          # JavaScript
          marketplaceReleases.astro-build.astro-vscode
          bradlc.vscode-tailwindcss
          dbaeumer.vscode-eslint
          esbenp.prettier-vscode
          marketplaceReleases.oxc.oxc-vscode
          marketplaceReleases.viijay-kr.react-ts-css
          marketplaceReleases.ms-playwright.playwright
          marketplaceReleases.vitest.explorer
          stylelint.vscode-stylelint
          unifiedjs.vscode-mdx

          # Nix
          jnoortheen.nix-ide

          # Other languages
          nefrob.vscode-just-syntax
          redhat.vscode-yaml
          tamasfe.even-better-toml

          # Spell checking
          streetsidesoftware.code-spell-checker
          marketplaceReleases.streetsidesoftware.code-spell-checker-danish

          # Theme
          (pkgs.callPackage ./_syntax-theme.nix {inherit (config.fireproof.theme) syntax;})

          # Keybindings
          k--kato.intellij-idea-keybindings
        ];
      };
    };
  };
}
