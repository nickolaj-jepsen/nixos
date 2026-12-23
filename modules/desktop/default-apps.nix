{
  flake.modules.nixos.default-apps = {
    config,
    lib,
    pkgs,
    ...
  }: {
    config = lib.mkIf config.fireproof.desktop.enable {
      environment.systemPackages = [
        pkgs.celluloid
        pkgs.loupe
        pkgs.gnome-text-editor
        pkgs.file-roller
      ];

      xdg.terminal-exec = {
        enable = true;
        settings.default = ["kitty.desktop"];
      };
    };
  };

  flake.modules.homeManager.default-apps = {
    config,
    lib,
    pkgs,
    ...
  }: let
    assoc = app: types: lib.genAttrs types (_: app);

    browser = "firefox.desktop";
    image = "org.gnome.Loupe.desktop";
    media = "io.github.celluloid_player.Celluloid.desktop";
    # Zed only exists with dev; text/plain is the fallback for every unlisted text type.
    text =
      if config.fireproof.dev.enable
      then code
      else "org.gnome.TextEditor.desktop";
    # Both editors stay installed; fireproof.desktop.editor picks the xdg handler.
    editors = {
      zed = "dev.zed.Zed.desktop";
      vscode = "code.desktop";
    };
    code = editors.${config.fireproof.desktop.editor};
    # Luciole browses archives in-app but its CLI takes directory paths, not archive files.
    archiver = "org.gnome.FileRoller.desktop";
  in {
    # The same choice for the folder menu in pi's parent extension, which reads it from
    # the session's environment; not gated on Linux, so a Mac's menu follows it too.
    # The agents' `open` plugin reads agents/open.json instead (modules/scripts).
    config = lib.mkMerge [
      (lib.mkIf config.fireproof.desktop.enable {
        home.sessionVariables.FIREPROOF_EDITOR = config.fireproof.desktop.editor;
      })
      (lib.mkIf (config.fireproof.desktop.enable && pkgs.stdenv.hostPlatform.isLinux) {
        xdg.mimeApps = {
          enable = true;
          defaultApplications = lib.mkMerge [
            (assoc browser [
              "text/html"
              "application/xhtml+xml"
              "x-scheme-handler/http"
              "x-scheme-handler/https"
              "x-scheme-handler/about"
              "x-scheme-handler/unknown"
              "x-scheme-handler/mailto"
              "application/rss+xml"
              "application/rdf+xml"
              "application/xhtml_xml"
            ])
            (assoc image [
              "image/png"
              "image/jpeg"
              "image/gif"
              "image/webp"
              "image/svg+xml"
              "image/bmp"
              "image/tiff"
              "image/avif"
              "image/heif"
              "image/apng"
              "image/jp2"
              "image/jxl"
              "image/qoi"
              "image/x-qoi"
              "image/svg+xml-compressed"
              "image/vnd.microsoft.icon"
              "image/x-dds"
              "image/x-exr"
              "image/x-portable-anymap"
              "image/x-portable-bitmap"
              "image/x-portable-graymap"
              "image/x-portable-pixmap"
              "image/x-tga"
              "image/x-win-bitmap"
              "image/x-xbitmap"
              "image/x-xpixmap"
            ])
            {"application/pdf" = "org.gnome.Evince.desktop";}
            (assoc media [
              "video/mp4"
              "video/x-matroska"
              "video/webm"
              "video/x-msvideo"
              "video/quicktime"
              "audio/mpeg"
              "audio/flac"
              "audio/ogg"
              "audio/wav"
              "audio/x-m4a"
              "audio/aac"
            ])
            (assoc text [
              "text/plain"
              "text/x-log"
              "text/csv"
              "text/xml"
              "text/markdown"
              "application/json"
              "application/x-yaml"
              "application/xml"
              "text/x-c"
              "text/x-chdr"
              "text/x-c++src"
              "text/x-c++hdr"
              "text/x-makefile"
              "text/x-tex"
            ])
            (lib.mkIf config.fireproof.dev.enable (assoc code [
              "text/x-python"
              "text/x-csrc"
              "text/x-java"
              "text/x-shellscript"
              "application/x-shellscript"
              "application/javascript"
            ]))
            {"inode/directory" = "dev.noctalia.luciole.desktop";}
            (assoc archiver [
              "application/zip"
              "application/x-zip"
              "application/x-zip-compressed"
              "application/x-tar"
              "application/x-gtar"
              "application/x-compressed-tar"
              "application/x-bzip2-compressed-tar"
              "application/x-xz-compressed-tar"
              "application/x-zstd-compressed-tar"
              "application/gzip"
              "application/x-7z-compressed"
              "application/x-rar"
              "application/vnd.rar"
              "application/x-bzip2"
              "application/x-xz"
              "application/zstd"
            ])
          ];
        };

        # Apps rewrite mimeapps.list on "set as default"/first launch; reclaim it on every switch
        # instead of failing activation, so the declared defaults stay authoritative.
        xdg.configFile."mimeapps.list".force = true;
      })
      (lib.mkIf (config.fireproof.desktop.enable && config.fireproof.dev.enable && pkgs.stdenv.hostPlatform.isDarwin) (let
        darwinEditors = {
          zed = {
            bundleId = "dev.zed.Zed";
            appPath = "/Applications/Zed.app";
          };
          vscode = {
            bundleId = "com.microsoft.VSCode";
            appPath = "/Applications/Visual Studio Code.app";
          };
        };
        chosen = darwinEditors.${config.fireproof.desktop.editor};
        targets = [
          "public.plain-text"
          "public.source-code"
          "public.shell-script"
          "public.json"
          "public.yaml"
          "public.xml"
          ".md"
          ".nix"
          ".toml"
          ".ts"
          ".tsx"
          ".js"
          ".jsx"
          ".py"
          ".rs"
          ".go"
          ".fish"
          ".just"
          ".css"
          ".scss"
          ".sql"
          ".csv"
          ".log"
        ];
        duti = lib.getExe pkgs.duti;
      in {
        # Bind code/text UTIs and extensions to the chosen editor. Deliberately skip
        # http/https: macOS prompts with a confirmation dialog on every switch.
        home.activation.darwinDefaultApps = lib.hm.dag.entryAfter ["writeBoundary"] ''
          if [ -d ${lib.escapeShellArg chosen.appPath} ]; then
            for target in ${lib.escapeShellArgs targets}; do
              $DRY_RUN_CMD ${duti} -s ${lib.escapeShellArg chosen.bundleId} "$target" all 2>/dev/null || true
            done
          fi
        '';
      }))
    ];
  };
}
