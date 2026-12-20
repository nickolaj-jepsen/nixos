# Google Antigravity: the CLI (`agy`) and the desktop app, with the skills, context and MCP
# servers every other agent gets. The app, the CLI and the IDE all read ~/.gemini/config, so
# one copy there serves them all. Both packages come from nixpkgs-unstable; on the Mac the app
# is the `antigravity` cask. No LSP: Antigravity documents no way to configure a server.
{
  flake.modules.darwin.antigravity = {
    config,
    lib,
    ...
  }: {
    config = lib.mkIf (config.fireproof.desktop.enable && config.fireproof.dev.enable && config.fireproof.dev.profile == "full" && config.fireproof.trusted) {
      homebrew.casks = ["antigravity"];
    };
  };

  flake.modules.homeManager.antigravity = {
    config,
    lib,
    pkgs,
    ...
  }: let
    homeDir = config.home.homeDirectory;
    phoenix = import ./phoenix-client/_client.nix {inherit config;};
    agentScope = import ./_agent-scope.nix {inherit pkgs lib;};
    agy = pkgs.writeShellScriptBin "agy" ''
      # It otherwise updates itself in the background, past the version pinned here.
      export AGY_CLI_DISABLE_AUTO_UPDATE=true
      ${agentScope "agy"}
      exec ${lib.getExe pkgs.unstable.antigravity-cli} "$@"
    '';

    # Wildcard rules from claude-code/default.nix that agy's prefix/absolute-path
    # permission rules cannot express cleanly.
    safetyGuard = pkgs.writeShellApplication {
      name = "agy-safety-guard";
      runtimeInputs = [pkgs.jq pkgs.gnugrep];
      runtimeEnv.HOME_DIR = homeDir;
      text = ''
        input=$(cat)
        tool=$(jq -r '.toolCall.name // empty' <<<"$input")
        case "$tool" in
        run_command)
          cmd=$(jq -r '.toolCall.args.CommandLine // empty' <<<"$input")
          if grep -Eq 'ao-prod|b2c-production' <<<"$cmd"; then
            printf '%s\n' '{"decision":"ask","reason":"Command references a production environment"}'
            exit 0
          fi
          if grep -Eq '(^|[;&|][[:space:]]*)scw[[:space:]].*\b(delete|terminate|poweroff|reboot)\b' <<<"$cmd"; then
            printf '%s\n' '{"decision":"ask","reason":"Destructive Scaleway command"}'
            exit 0
          fi
          ;;
        read_file | view_file)
          path=$(jq -r '.toolCall.args.Path // .toolCall.args.AbsolutePath // empty' <<<"$input")
          case "$path" in
          /run/user/*/secrets | /run/user/*/secrets/* | "$HOME_DIR"/.ssh/id_* | .env | */.env)
            printf '%s\n' '{"decision":"deny","reason":"Blocked secret path"}'
            exit 0
            ;;
          esac
          ;;
        esac
        printf '{}\n'
      '';
    };

    # Plain alt+<letter> belongs to zellij (matches modules/programs/pi/default.nix).
    keybindings = {
      "subagent.jump_to_waiting" = ["alt+shift+j"];
      "swarm.board" = ["alt+shift+s"];
      "swarm.dismiss" = ["alt+shift+x"];
    };

    hooks = {
      safety-guard.PreToolUse = [
        {
          matcher = "run_command|read_file|view_file";
          hooks = [
            {
              type = "command";
              command = lib.getExe safetyGuard;
            }
          ];
        }
      ];
    };
  in {
    config = lib.mkIf (config.fireproof.dev.enable && config.fireproof.dev.profile == "full" && config.fireproof.trusted) (lib.mkMerge [
      {
        programs.antigravity-cli = {
          enable = true;
          package = agy;
          # Pulls in programs.mcp.servers (see modules/programs/mcp/default.nix).
          enableMcpIntegration = true;
          # The app and the CLI write their own changes to the MCP file and settings.json,
          # so merge into them. `model` is left unset to preserve `/model` picks.
          mutableSettings = true;
          context.AGENTS = ./agent-context.md;

          settings = {
            "$schema" = "https://antigravity.google/schemas/v1/settings.json";
            agentMode = "auto";
            altScreenMode = "always";
            colorScheme = "terminal";
            enableTerminalSandbox = true;
            notifications = true;
            toolPermission = "proceed-in-sandbox";
            usageIndicators = ["context" "quota" "reset"];
          };

          permissions = {
            # `command(...)` is always a prefix match, so bare-only installs (`npm install`,
            # `pnpm install`, `uv sync`) stay out of `allow`.
            allow = [
              "write_file(${config.xdg.dataHome}/agents/store)"
              # Git — write verbs only (not `git checkout`, which also discards edits).
              "command(git add)"
              "command(git commit)"
              "command(git checkout -b)"
              "command(git switch)"
              "command(git stash)"
              "command(git fetch)"
              "command(git rebase)"
              "command(git merge)"
              "command(git cherry-pick)"
              "command(git worktree)"
              "command(git remote)"
              "command(git tag)"
              # GitHub
              "command(gh pr)"
              "command(gh issue)"
              "command(gh repo view)"
              "command(gh run)"
              # Cargo
              "command(cargo build)"
              "command(cargo test)"
              "command(cargo check)"
              "command(cargo clippy)"
              "command(cargo fmt)"
              # NPM / PNPM
              "command(npm run)"
              "command(npm test)"
              "command(pnpm run)"
              "command(pnpm test)"
              "command(pnpm exec)"
              # uv
              "command(uv run)"
              # Nix
              "command(nix fmt)"
              "command(nix flake check)"
              "command(nix flake show)"
              "command(nix flake metadata)"
              "command(nix eval)"
              "command(nix build)"
              # Just / DS
              "command(just)"
              "command(ds)"
            ];
            # Outranks `allow` in every mode (`Deny > Ask > Allow`). Wildcard prod/scw
            # guards live in the `safety-guard` PreToolUse hook above.
            ask = [
              "command(just switch)"
              "command(just boot)"
              "command(just deploy-remote)"
              "command(just gc)"
              "command(just secret show)"
              "command(gh pr merge)"
              "command(gh pr create)"
              "command(gh pr comment)"
              "command(gh pr review)"
              "command(gh issue create)"
              "command(gh issue comment)"
            ];
            # Sandbox mode requires absolute paths in `read_file`/`write_file` rules;
            # wildcard secret paths (`/run/user/*/secrets`, `~/.ssh/id_*`, `*/.env`) are
            # denied by the `safety-guard` PreToolUse hook.
            deny =
              [
                "read_file(/run/secrets)"
                "read_file(/etc/age)"
                "read_file(${config.xdg.configHome}/age)"
                "read_file(${homeDir}/.claude/.credentials.json)"
                "read_file(${homeDir}/.claude-work/.credentials.json)"
                "read_file(${config.xdg.configHome}/scw/config.yaml)"
                "command(scw config get secret-key)"
                "command(scw config dump)"
              ]
              ++ lib.optional phoenix.enabled "read_file(${phoenix.path})";
          };
        };

        # Not the module's `skills`: that is the CLI's own directory, which the app never reads.
        home.file =
          {
            ".gemini/antigravity-cli/keybindings.json".text = builtins.toJSON keybindings;
            ".gemini/config/hooks.json".text = builtins.toJSON hooks;
          }
          // lib.mapAttrs' (name: source: lib.nameValuePair ".gemini/config/skills/${name}" {inherit source;})
          config.fireproof.agents.skills;

        fireproof.writableConfigs = {
          antigravity-keybindings.file = ".gemini/antigravity-cli/keybindings.json";
          antigravity-hooks.file = ".gemini/config/hooks.json";
        };
      }
      (lib.mkIf (config.fireproof.desktop.enable && pkgs.stdenv.hostPlatform.isLinux) {
        home.packages = [pkgs.unstable.antigravity-hub];
        # The browser sign-in returns through this link; the managed mimeapps list would
        # otherwise drop the handler.
        xdg.mimeApps.defaultApplications."x-scheme-handler/antigravity" = "antigravity-hub.desktop";
      })
    ]);
  };
}
