# Herdr: a desktop app for terminals and coding agents, plus herdr-core (the
# background program they actually run in; `hc` is its CLI). Both come from
# nixpkgs-unstable, and pi's PI_HERDR_HC is the same herdr-core, so only one
# lands. They are built here rather than by Herdr's installer, which means
# Herdr's own updater stays out of it — the nixpkgs build says so in Settings →
# Updates. herdr-desktop carries its herdr-core's store path, and herdr-core on
# PATH keeps `hc` beside it for agents in any terminal.
{inputs, ...}: {
  flake.modules.homeManager.herdr = {
    config,
    lib,
    pkgs,
    ...
  }: let
    c = config.fireproof.theme.colors;
    json = pkgs.formats.json {};
    # Walkthrough v0.10.0. Updates are explicit rev/hash bumps, never a runtime clone.
    walkthrough = pkgs.fetchFromGitHub {
      owner = "dmazlum";
      repo = "herdr-walkthrough";
      rev = "8d35fd16c225dfe68769a0e8fa85a103bcac013e";
      hash = "sha256-GsPw5aJb0YzMxfe3whXmc8yYSETk9MnILgxgahEoJqI=";
    };
    isDarwin = pkgs.stdenv.hostPlatform.isDarwin;
    appMod =
      if isDarwin
      then "cmd"
      else "ctrl-shift";
    paneMod =
      if isDarwin
      then "cmd-alt"
      else "ctrl-alt";
    # keys.json is the entire map, not an overlay on Herdr's defaults. Spaces
    # take the familiar terminal-tab shortcuts; inner tabs stay palette-only.
    keys = json.generate "herdr-keys.json" {
      global =
        {
          "${appMod}-t" = "space.new";
          "${appMod}-w" = "pane.close";
          "ctrl-tab" = "space.next";
          "ctrl-shift-tab" = "space.prev";
          "${
            if isDarwin
            then "cmd-shift-]"
            else "ctrl-shift-right"
          }" = "space.next";
          "${
            if isDarwin
            then "cmd-shift-["
            else "ctrl-shift-left"
          }" = "space.prev";
          "f2" = "space.rename";

          "${appMod}-enter" = "pane.split:right";
          "${
            if isDarwin
            then "cmd-shift-d"
            else "ctrl-shift-d"
          }" = "pane.split:down";
          "${
            if isDarwin
            then "cmd-shift-enter"
            else "ctrl-shift-z"
          }" = "pane.zoom";

          "${
            if isDarwin
            then "cmd-shift-p"
            else "ctrl-shift-p"
          }" = "app.palette";
          # GPUI recognizes two clean Shift taps within its one-second sequence
          # timeout; Shift used with another key does not count as a tap.
          "shift shift" = "app.palette";
          "${
            if isDarwin
            then "cmd-p"
            else "ctrl-shift-k"
          }" = "mod.open:picker";
          "${
            if isDarwin
            then "cmd-,"
            else "ctrl-,"
          }" = "app.settings";
          "${appMod}-=" = "app.zoom_in";
          "${appMod}-+" = "app.zoom_in";
          "${appMod}--" = "app.zoom_out";
          "${appMod}-0" = "app.zoom_reset";
          "${appMod}-b" = "layout.toggle:sidebar";
          "ctrl-shift-l" = "layout.switch";

          "${
            if isDarwin
            then "cmd-shift-k"
            else "ctrl-alt-k"
          }" = "mod.open:walkthrough";
          # The nested sidebar's Needs you list: show the agent waiting longest.
          "${
            if isDarwin
            then "cmd-shift-j"
            else "ctrl-shift-j"
          }" = "nested-spaces.next-needs";
          # Answer that agent's question from where you are.
          "${
            if isDarwin
            then "cmd-shift-a"
            else "ctrl-shift-a"
          }" = "nested-spaces.answer";
        }
        // lib.optionalAttrs isDarwin {
          "cmd-m" = "window.minimize";
        }
        # Digits pick a space with the app modifier and an agent with the pane
        # one, in the order agent.next walks them.
        // builtins.listToAttrs (lib.concatMap (n: [
          {
            name = "${appMod}-${toString n}";
            value = "space.select:${toString n}";
          }
          {
            name = "${paneMod}-${toString n}";
            value = "agent.select:${toString n}";
          }
        ]) (lib.range 1 9))
        // builtins.listToAttrs (lib.concatMap (direction: [
          {
            name = "${paneMod}-${direction}";
            value = "pane.go:${direction}";
          }
          {
            name = "${paneMod}-shift-${direction}";
            value = "pane.swap:${direction}";
          }
        ]) ["left" "right" "up" "down"])
        # Resize moves the focused pane's border. Linux takes the letters:
        # alt+shift+up/down is pi's line scroll, which a binding here would swallow.
        // lib.mapAttrs' (key: direction: lib.nameValuePair key "pane.resize:${direction}") (
          if isDarwin
          then {
            "ctrl-cmd-left" = "left";
            "ctrl-cmd-down" = "down";
            "ctrl-cmd-up" = "up";
            "ctrl-cmd-right" = "right";
          }
          else {
            "alt-shift-h" = "left";
            "alt-shift-j" = "down";
            "alt-shift-k" = "up";
            "alt-shift-l" = "right";
          }
        );
      terminal =
        {
          "ctrl-shift-c" = "terminal.copy";
          "ctrl-shift-v" = "terminal.paste";
          "${appMod}-f" = "terminal.search";
          # Do not restore the default Ctrl+V image-paste or hard-coded word
          # navigation: the shell/TUI owns its input and negotiated key protocol.
          "ctrl-enter" = "terminal";
        }
        // lib.optionalAttrs isDarwin {
          "cmd-c" = "terminal.copy";
          "cmd-v" = "terminal.paste";
          "cmd-a" = "terminal.select_all";
        };
    };
    settings = json.generate "herdr-theme-settings.json" {
      theme = "fireproof";
      appearance = "dark";
      font = config.fireproof.theme.font.family;
    };
    theme = json.generate "herdr-fireproof.json" {
      background = "#${c.bg}";
      foreground = "#${c.fg}";
      selection = "#${c.uiAlt}";
      cursor = "#${c.fg}";
      ansi = map (color: "#${color}") config.fireproof.theme.ansi;
      colors = {
        # One Kitty-colored surface for panels, bars and terminals. The main
        # layout already has 8px gutters; only their canvas is lighter.
        surface = "#${c.bg}";
        canvas = "#${c.bgAlt}";
        chrome = "#${c.bg}";
        popover = "#${c.bg}";
        raised = "#${c.bg}";
        hover = "#${c.bgAlt}";
        selected = "#${c.ui}";
        border = "#${c.bgAlt}";
        input = "#${c.bg}";
        muted = "#${c.fgAlt}";
        dim = "#${c.muted}";
        accent = "#${c.accent}";
        accent_foreground = "#${c.black}";
        solid = "#${c.fg}";
        solid_foreground = "#${c.bg}";
        working = "#${c.blue}";
        blocked = "#${c.orange}";
        done = "#${c.green}";
        idle = "#${c.muted}";
        unknown = "#${c.muted}";
      };
    };
    programs = json.generate "herdr-programs.json" {
      programs = lib.optionalAttrs config.fireproof.claude-code.work.enable {
        claude-work = {
          name = "Claude Code (work)";
          icon = "icons/claude.svg";
          run = ["claude-work"];
          tint = false;
          tile = "#1c1d21";
          color = "#ffffff";
        };
      };
    };
    uiDefaults = json.generate "herdr-ui-defaults.json" {layout = "nested";};
    # What the mods of the agents' herdr-ui read about this machine instead of holding it in
    # their code (its README, "The machine's file"): where checkouts are, which GitHub
    # organisation is work, the agent a work-queue card starts, and each machine's color.
    uiMachine = machines:
      json.generate "herdr-ui-machine.json" {
        inherit machines;
        checkouts = ["nixos" "dev/*" "dev/devenv-tilt/projects/*" "Development/*" "Development/devenv-tilt/projects/*"];
        workqueue = {
          workOrg = "Digital-Udvikling";
          agents = {
            work =
              if config.fireproof.claude-code.work.enable
              then "claude-work"
              else "claude";
            personal = "claude";
          };
        };
      };
    # Each machine wears one color in the sidebar wherever it is seen, by its name in Herdr;
    # this computer ("") wears its own, or the theme's accent when it has none.
    hereMachines.colors =
      machineColors
      // {"" = machineColors.${config.fireproof.hostname} or "#${c.accent}";};
    # From Windows this distribution is the machine `wsl`, the name New space adds it under. The
    # work is in it, so it wears the desktop's color and Windows itself a quiet one.
    windowsMachines = {
      home = "wsl";
      colors =
        machineColors
        // {
          "" = "#${c.muted}";
          wsl = machineColors.desktop;
        };
    };
    # Flexoki accents, never green, orange, red or cyan: done, blocked, failing and the
    # worktree's tree. The desktop has the theme's accent.
    machineColors = {
      desktop = "#${c.accent}";
      dev = "purple";
      homelab = "yellow";
      macbook = "blue";
      minilab = "magenta";
    };
    uiSource = inputs.agents.packages.${pkgs.stdenv.hostPlatform.system}.herdr-ui;
    syncHerdrUi = pkgs.writeShellApplication {
      name = "sync-herdr-ui";
      runtimeInputs = [pkgs.coreutils pkgs.findutils pkgs.gnugrep];
      text = ''
        src=${lib.escapeShellArg "${uiSource}"}
        dest=''${1:-${lib.escapeShellArg "${config.xdg.configHome}/herdr-app"}}
        state=''${2:-${lib.escapeShellArg "${config.xdg.stateHome}/herdr-ui-files"}}
        mkdir -p "$dest" "$(dirname "$state")"
        next=$(mktemp)
        trap 'rm -f "$next"' EXIT
        for top in mods layouts; do
          [ -d "$src/$top" ] || continue
          while IFS= read -r -d "" rel; do
            printf '%s\n' "$rel" >>"$next"
            mkdir -p "$(dirname "$dest/$rel")"
            if [ ! -f "$dest/$rel" ] || [ -L "$dest/$rel" ] || ! cmp -s "$src/$rel" "$dest/$rel"; then
              rm -f "$dest/$rel"
              install -m644 "$src/$rel" "$dest/$rel"
            fi
          done < <(cd "$src" && find "$top" -type f -print0)
        done
        if [ -f "$state" ]; then
          while IFS= read -r old; do
            [ -n "$old" ] || continue
            if ! grep -Fxq "$old" "$next"; then
              rm -f "$dest/$old"
            fi
          done <"$state"
        fi
        sort -u "$next" >"$state"
      '';
    };

    inherit (config.fireproof.herdr-core) windowsHome;
    # Real files, as Windows can't follow a link into the Nix store.
    windowsFiles = pkgs.linkFarm "herdr-windows-files" {
      ".config/agents/herdr-ui.json" = uiMachine windowsMachines;
      ".config/herdr-app/themes/fireproof.json" = theme;
      ".config/herdr-app/mods/walkthrough" = "${walkthrough}/mods/walkthrough";
      ".config/herdr-app/AGENTS.local.md" = pkgs.writeText "herdr-windows-agents.md" ''
        # This machine's Herdr setup (Windows)

        Most of this folder is written by the NixOS distribution in WSL
        (`${config.fireproof.hostname}`), so an edit made here does not last. Make it
        at the source, inside WSL:

        - **The `nested` layout and the mods it uses** come from
          `apps/herdr-ui` in `nickolaj-jepsen/agents` (`~/dev/agents`). Read its
          README, change them there, bump the flake input, and run `just switch`.
        - **`keys.json`, the `fireproof` theme, `mods/walkthrough`, this file, and
          the values set in `settings.json` and `programs.json`** come from
          `modules/programs/herdr.nix` in `~/nixos` and win again on the next switch.
        - **`../agents/herdr-ui.json`**, what the mods read about this machine, comes
          from there too.
        - **Herdr and its herdr-core for Windows** come from Herdr's Windows
          installer, not Nix.
      '';
    };
    windowsSync = pkgs.writeShellApplication {
      name = "herdr-windows-sync";
      runtimeInputs = [pkgs.coreutils pkgs.diffutils pkgs.findutils pkgs.jq syncHerdrUi];
      text = ''
        home=$1
        app=$home/.config/herdr-app
        # Not mounted, or another user's: writing would make a Linux folder in its place.
        if [ ! -d "$home" ]; then
          echo "herdr: $home is not there, so Herdr on Windows was left as it is" >&2
          exit 1
        fi
        merge_json() {
          local file=$1 defaults=$2 mode=''${3:-merge} tmp
          mkdir -p "$(dirname "$file")"
          tmp=$(mktemp "$file.XXXXXX")
          if [ "$mode" = replace ]; then
            cp "$defaults" "$tmp"
          elif [ -f "$file" ]; then
            jq -e 'type == "object"' "$file" >/dev/null
            if [ "$mode" = defaults ]; then
              jq --slurpfile defaults "$defaults" '$defaults[0] * .' "$file" >"$tmp"
            else
              jq --slurpfile defaults "$defaults" '. * $defaults[0]' "$file" >"$tmp"
            fi
          else
            cp "$defaults" "$tmp"
          fi
          # Herdr reloads what is written, so a file that is the same stays untouched.
          if cmp -s "$tmp" "$file"; then
            rm -f "$tmp"
            return 0
          fi
          chmod 600 "$tmp"
          mv "$tmp" "$file"
        }
        while IFS= read -r -d "" file; do
          if cmp -s "${windowsFiles}/$file" "$home/$file"; then continue; fi
          mkdir -p "$(dirname "$home/$file")"
          tmp=$(mktemp "$home/$file.XXXXXX")
          cat "${windowsFiles}/$file" > "$tmp"
          mv "$tmp" "$home/$file"
        done < <(find -L "${windowsFiles}" -type f -printf '%P\0')
        sync-herdr-ui "$app" "$home/.local/state/herdr-ui-files"
        if ! jq -e 'has("layout")' "$app/shared.json" >/dev/null 2>&1; then
          merge_json "$app/shared.json" ${uiDefaults} defaults
        fi
        merge_json "$app/settings.json" ${settings} merge
        merge_json "$app/keys.json" ${keys} replace
        merge_json "$app/programs.json" ${programs} merge
      '';
    };
  in {
    config = lib.mkMerge [
      (lib.mkIf config.fireproof.herdr-core.enable {
        home.packages = [pkgs.unstable.herdr-core];
        # Herdr starts an agent as `fish -ic 'command claude; exec fish -i'`, and fish gives a
        # `-c` command no job control: the agent stays in fish's process group, so the terminal's
        # foreground, whose folder Herdr reports as the pane's live folder, is fish. When the agent
        # moves into a worktree, the sidebar and the space's name stay where it was launched.
        # Full job control makes the agent its own foreground group.
        programs.fish.interactiveShellInit = ''
          set -q HC_TERMINAL_ID; and status job-control full
        '';
      })
      (lib.mkIf config.fireproof.desktop.enable {
        home.packages = [pkgs.unstable.herdr-desktop];
        xdg.configFile."agents/herdr-ui.json".source = uiMachine hereMachines;

        # Link the whole mod so removed upstream files disappear on upgrades too.
        # Walkthrough stores reports/preferences outside its source directory.
        xdg.configFile."herdr-app/mods/walkthrough".source = "${walkthrough}/mods/walkthrough";

        # Herdr's own AGENTS.md sends every agent working in this folder here.
        # Without it they edit the deployed copies, which the next switch replaces.
        xdg.configFile."herdr-app/AGENTS.local.md".text = ''
          # This machine's Herdr setup

          Most of this folder is generated, so an edit made here does not last.
          Make it at the source:

          - **The `nested` layout and the mods it uses** come from
            `apps/herdr-ui` in `nickolaj-jepsen/agents` (`~/dev/agents`): the
            files under its `src/layouts` and `src/mods`. Read its README,
            change them there, bump the flake input, and run `just switch`.
            Herdr's own shipped layouts and mods are left as they are.
          - **`keys.json`** is the whole key map, written from
            `modules/programs/herdr.nix` in `~/nixos` and replaced on every
            switch. The `fireproof` theme and the values that file sets in
            `settings.json` and `programs.json` come from there too, and win
            again on the next switch.
          - **`mods/walkthrough`** is a pinned third-party mod, linked from the
            Nix store.
          - **Herdr and herdr-core** are Nix packages pinned in `~/nixos`; they
            do not update themselves.

          This file is written from `~/nixos` as well and is read-only: a
          lasting note about this setup goes in that repository.
        '';

        xdg.configFile."herdr-app/themes/fireproof.json".source = theme;

        # Deploy the pinned herdr-ui artifact as writable files (Herdr watches
        # and reloads them; only changed files are rewritten).
        home.activation.herdrUi = lib.hm.dag.entryAfter ["linkGeneration"] ''
          run ${lib.getExe syncHerdrUi}
        '';

        # Herdr writes these files from its UI, so keep them writable via
        # writableConfigs. Settings and programs merge; keys are the complete
        # declarative map (retiring old default bindings); shared only seeds a
        # missing layout selection.
        fireproof.writableConfigs = {
          herdr-settings = {
            path = "${config.xdg.configHome}/herdr-app/settings.json";
            source = settings;
            mode = "merge";
            permissions = "600";
          };
          herdr-programs = {
            path = "${config.xdg.configHome}/herdr-app/programs.json";
            source = programs;
            mode = "merge";
            permissions = "600";
          };
          herdr-keys = {
            path = "${config.xdg.configHome}/herdr-app/keys.json";
            source = keys;
            mode = "reset";
            permissions = "600";
          };
          herdr-shared = {
            path = "${config.xdg.configHome}/herdr-app/shared.json";
            source = uiDefaults;
            mode = "defaults";
            permissions = "600";
          };
        };
      })
      (lib.mkIf (windowsHome != null) {
        assertions = [
          {
            assertion = !config.fireproof.desktop.enable;
            message = "fireproof.herdr-core.windowsHome is for a WSL host without a desktop.";
          }
        ];
        # Windows may hold a file open or be away, which must not stop a switch.
        home.activation.herdrWindows = lib.hm.dag.entryAfter ["linkGeneration"] ''
          run ${lib.getExe windowsSync} ${lib.escapeShellArg windowsHome} || warnEcho "Herdr on Windows was not fully updated"
        '';
      })
    ];
  };
}
