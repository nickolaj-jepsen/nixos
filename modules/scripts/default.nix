{
  flake.modules.homeManager.scripts = {
    pkgs,
    lib,
    config,
    ...
  }: let
    makeScript = {
      path,
      name ? lib.removeSuffix ".bash" (builtins.baseNameOf path),
      runtimeInputs ? [],
    }:
      pkgs.writeShellApplication {
        inherit name runtimeInputs;
        text = builtins.readFile path;
      };
    # The editor the desktop hands a path to, in its own argv: see editor-open.bash. It reads
    # PATH, so a host with no GUI editor opens nvim rather than pulling a GUI in.
    editor-open = pkgs.writeShellApplication {
      name = "editor-open";
      text =
        builtins.replaceStrings ["@editor@" "@bridgePort@"] [config.fireproof.desktop.editor (toString bridgePort)]
        (builtins.readFile ./editor-open.bash);
    };
    # Hands one request from the ssh reverse forward to the editor: see editor-open-bridge.bash.
    editor-open-bridge = pkgs.writeShellApplication {
      name = "editor-open-bridge";
      runtimeInputs = [pkgs.coreutils editor-open];
      text =
        builtins.replaceStrings ["@bridgeHosts@"] [(lib.concatStringsSep " " bridgeHosts)]
        (builtins.readFile ./editor-open-bridge.bash);
    };
    kittyEditorLinks = config.fireproof.desktop.enable && config.fireproof.dev.enable;
    # The apps the agents' `open` and `notes` plugins get beyond their built-in table
    # (apps/open/README.md): a note goes to the desktop's editor through editor-open, so a
    # remote session reaches it over the ssh forward, and the editor is the folder default
    # too. open.json names an app that is off the session's PATH by its absolute path.
    openApps =
      lib.optional config.fireproof.dev.enable {
        id = "editor-open";
        label = "Desktop editor";
        command = lib.getExe editor-open;
        file = ["--line" "{line}" "--" "{file}"];
      }
      ++ lib.optional config.fireproof.desktop.enable {
        # The built-in app of this id, listed first so it is the default.
        id =
          if config.fireproof.desktop.editor == "vscode"
          then "code"
          else "zed";
      }
      ++ lib.optional (config.fireproof.desktop.enable && pkgs.stdenv.hostPlatform.isDarwin) {
        id = "terminal";
        command = "kitty";
        dir = ["--directory" "{dir}"];
      };
    # Kitty matches the first rule, so notes come before general text files.
    kittyFileRule = match: opener: ''
      protocol file
      url ^file://(?:localhost)?/
      ${match}
      action launch --type=background -- ${opener} ''${FILE_PATH}
    '';
    # The editor answering another host's ssh connection is a GUI host's job too.
    editorBridge = config.fireproof.desktop.enable;
    # One request in, one editor out; a request that says nothing dies after a few seconds.
    bridgePort = 47110;
    # The hosts whose ssh sessions may ask this machine's editor to open a path, by the name
    # this ssh config knows them by: the ones running this config, gated like their blocks. A
    # name outside this list is refused by editor-open-bridge, since the editor would ssh to
    # whatever it was told with this machine's keys.
    bridgeHosts =
      lib.optionals config.fireproof.trusted ["homelab" "minilab" "desktop" "macbook" "phone-vm"]
      ++ lib.optionals config.fireproof.work.enable ["dev.ao"];
    # Nothing forwards to a host that runs the socket itself: sshd on the far end
    # could not bind the port under its local editor-open-bridge socket.
    forwardHosts = lib.subtractLists [config.fireproof.hostname "desktop" "laptop" "work" "macbook"] bridgeHosts;
  in {
    xdg.configFile."agents/open.json" = lib.mkIf config.fireproof.dev.enable {
      text = builtins.toJSON {apps = openApps;};
    };
    xdg.configFile."kitty/open-actions.conf" = lib.mkIf kittyEditorLinks {
      text = lib.concatStringsSep "\n" (
        map (path: kittyFileRule "path ${path}" "${lib.getExe editor-open} --") [
          "${config.xdg.dataHome}/agents/store/*.md"
          "*/.agents/store/*.md"
        ]
        ++ [(kittyFileRule "mime text/*" "${lib.getExe editor-open} --")]
      );
    };
    # Keep Kitty's standard file:line shortcut, but use the desktop editor.
    programs.kitty.keybindings."kitty_mod+p>n" =
      lib.mkIf kittyEditorLinks
      "kitten hints --type=linenum --linenum-action=background ${lib.getExe editor-open} --line {line} -- {path}";

    # The bridge on the GUI end: sshd on the remote forwards one connection here, and this
    # socket hands it to editor-open-bridge. The forward itself is declared below, per host.
    systemd.user.sockets = lib.mkIf (editorBridge && pkgs.stdenv.hostPlatform.isLinux) {
      editor-open-bridge = {
        Unit.Description = "editor-open requests forwarded from another host's ssh connection";
        Socket = {
          ListenStream = "127.0.0.1:${toString bridgePort}";
          Accept = true;
        };
        Install.WantedBy = ["sockets.target"];
      };
    };
    systemd.user.services = lib.mkIf (editorBridge && pkgs.stdenv.hostPlatform.isLinux) {
      "editor-open-bridge@" = {
        Unit.Description = "Open the path an ssh session on another host asked for";
        Service = {
          ExecStart = lib.getExe editor-open-bridge;
          StandardInput = "socket";
          # `ok` is the answer editor-open reads; the editor's own chatter stays in the journal.
          StandardOutput = "socket";
          StandardError = "journal";
        };
      };
    };
    launchd.agents.editor-open-bridge = lib.mkIf (editorBridge && pkgs.stdenv.hostPlatform.isDarwin) {
      enable = true;
      config = {
        ProgramArguments = [
          "${pkgs.writeShellScript "editor-open-bridge-darwin" ''
            export PATH="/opt/homebrew/bin:/run/current-system/sw/bin:${config.home.profileDirectory}/bin:/usr/bin:/bin"
            exec ${lib.getExe editor-open-bridge}
          ''}"
        ];
        inetdCompatibility.Wait = false;
        Sockets.Listeners = {
          SockNodeName = "127.0.0.1";
          SockServiceName = toString bridgePort;
          SockType = "stream";
          SockFamily = "IPv4";
        };
        StandardErrorPath = "${config.home.homeDirectory}/Library/Logs/editor-open-bridge.err.log";
      };
    };
    # The remote end needs SetEnv to reach it (sshd's AcceptEnv in modules/system/ssh/default.nix) and
    # the forward to be there before it starts.
    programs.ssh.settings = lib.mkIf editorBridge (
      lib.genAttrs forwardHosts (host: {
        SetEnv = {EDITOR_OPEN_HOST = host;};
        RemoteForward = ["127.0.0.1:${toString bridgePort} 127.0.0.1:${toString bridgePort}"];
      })
    );

    age.secrets = lib.optionalAttrs (config.fireproof.scripts.tunnel-home.enable && pkgs.stdenv.hostPlatform.isLinux) {
      tunnel-home = {
        file = ./tunnel-home.age;
        description = "Body of the tunnel-home script";
        issuer = "in-house";
        flags = ["disclosure"];
      };
    };

    home.packages =
      [
        (makeScript {
          path = ./port-kill.bash;
          runtimeInputs = with pkgs; [
            lsof
            procps
            coreutils
          ];
        })
        (makeScript {
          path = ./ssh-select.bash;
          runtimeInputs = with pkgs; [
            fzf
            openssh
            gawk
            gnused
            coreutils
          ];
        })
        (makeScript {
          path = ./ghpr.bash;
          runtimeInputs = with pkgs; [
            unstable.gh # same build as programs.gh, so only one lands in the closure
            fzf
            util-linux # for column
            gawk
            less
            coreutils
          ];
        })
        (pkgs.wt.override {withCargo = config.fireproof.dev.enable && config.fireproof.dev.profile == "full";})
      ]
      # Every dev host: a remote shell without a GUI editor opens nvim.
      ++ lib.optional config.fireproof.dev.enable editor-open
      # systemd-only scripts (the systemd package isn't built on darwin).
      ++ lib.optionals pkgs.stdenv.hostPlatform.isLinux [
        (makeScript {
          path = ./reboot-windows.bash;
          runtimeInputs = with pkgs; [
            efibootmgr
            gnused
            coreutils
            systemd # for systemctl
          ];
        })
        (makeScript {
          path = ./journalctl-select.bash;
          runtimeInputs = with pkgs; [
            fzf
            systemd
            gnused
            coreutils
          ];
        })
      ]
      # The secret body gets no build-time shellcheck — test before committing.
      ++ lib.optionals (config.fireproof.scripts.tunnel-home.enable && pkgs.stdenv.hostPlatform.isLinux) [
        (pkgs.writeShellApplication {
          name = "tunnel-home";
          runtimeInputs = with pkgs; [
            sshuttle
            openssh
            nftables
            iptables
            iproute2 # the dummy link that carries the work DNS routes
            systemd # resolvectl
            tailscale
            jq
            gawk
            coreutils
          ];
          text = ''
            exec ${lib.getExe pkgs.bash} "${config.age.secrets.tunnel-home.path}" "$@"
          '';
        })
      ]
      # Linux desktop only. It talks to the running Noctalia, so `noctalia` comes from the
      # session's PATH: the client that matches the shell.
      ++ lib.optionals (config.fireproof.desktop.enable && pkgs.stdenv.hostPlatform.isLinux) [
        (makeScript {path = ./screenshot.bash;})
      ];
  };
}
