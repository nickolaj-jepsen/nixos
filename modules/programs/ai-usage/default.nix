{
  flake.modules.homeManager.ai-usage = {
    config,
    lib,
    pkgs,
    ...
  }: let
    fp = config.fireproof;
    home = config.home.homeDirectory;
    # Same condition agents.nix deploys the agent API keys under.
    hasAgentKeys = fp.dev.pi.enable;

    providers =
      [
        {
          id = "claude";
          kind = "claude";
          name = "Claude";
          short = "C";
          icon = "claude";
          configDir = "${home}/.claude";
          clientVersion = pkgs.claude-code.version;
        }
      ]
      ++ lib.optional fp.dev.pi.enable {
        id = "anthropic";
        kind = "anthropic-credits";
        # The Max plan's API credit: a line under the Claude entry's name, not an
        # entry of its own. The name only shows there when it fails.
        partOf = "claude";
        name = "API credit";
        sessionKeyFile = config.age.secrets.anthropic-console-session.path;
        orgId = "16cf6a94-7fae-421d-9ea6-29787833a032";
      }
      ++ lib.optional fp.claude-code.work.enable {
        id = "claude-work";
        kind = "claude";
        name = "Claude (work)";
        short = "CW";
        icon = "claude";
        badge = "W";
        configDir = "${home}/.claude-work";
        clientVersion = pkgs.claude-code.version;
      }
      ++ lib.optional hasAgentKeys {
        id = "command-code";
        kind = "command-code";
        name = "Command Code";
        short = "CC";
        keyFile = config.age.secrets.command-code-api-key.path;
      }
      ++ lib.optional hasAgentKeys {
        id = "opencode-go";
        kind = "opencode-go";
        name = "OpenCode Go";
        short = "OC";
        icon = "opencode";
        keyFile = config.age.secrets.opencode-go-api-key.path;
        # All three bite at different burst lengths, and weekly runs hotter than
        # monthly in practice, so none of them is noise.
        windows = ["rolling" "weekly" "monthly"];
      }
      ++ lib.optional hasAgentKeys {
        id = "mistral";
        kind = "mistral";
        name = "Mistral";
        short = "MI";
        keyFile = config.age.secrets.mistral-api-key.path;
      }
      ++ lib.optional (fp.dev.profile == "full") {
        id = "antigravity";
        kind = "antigravity";
        name = "Antigravity";
        short = "AG";
        icon = "gemini";
        # Not the `agy` wrapper, which would open a systemd scope for every poll.
        agy = lib.getExe pkgs.unstable.antigravity-cli;
      }
      # The AI Ultra allowance for other apps, apart from Antigravity's. A pilot that Google
      # ends on 2027-01-09.
      ++ lib.optional hasAgentKeys {
        id = "google-ai-ultra";
        kind = "google-ai-ultra";
        name = "Gemini (pi)";
        short = "GP";
        icon = "gemini";
        badge = "P";
        # What `/login google-ai-ultra` in pi writes and pi refreshes; only read here.
        authFile = "${home}/.pi/agent/auth.json";
      };
  in {
    config = lib.mkIf (fp.dev.enable && fp.trusted) {
      home.packages = [pkgs.ai-usage];
      xdg.configFile."ai-usage/config.json".text = builtins.toJSON {inherit providers;};

      # The Console's browser `sessionKey` cookie (sk-ant-sid…), the only auth its
      # credit balance endpoint takes. Expires about monthly or on Console logout;
      # refresh with `just secret set anthropic-console-session --force`.
      age.secrets.anthropic-console-session = lib.mkIf fp.dev.pi.enable {
        file = ./anthropic-console-session.age;
        description = "Anthropic Console sessionKey cookie";
        issuer = "Anthropic";
        roll = "manual";
        mode = "0600";
      };
    };
  };
}
