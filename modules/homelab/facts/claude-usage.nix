# The client half of ./default.nix: once an hour, the token totals of this machine's Claude Code
# transcripts go to the homelab (locally on homelab, over ssh elsewhere). pkgs/claude-usage decides what may leave.
{
  flake.modules.homeManager.claude-usage = {
    config,
    lib,
    pkgs,
    ...
  }: let
    cfg = config.fireproof.claude-code.usage-report;
    host = config.fireproof.hostname;
    isHomelab = host == "homelab";
    report = pkgs.writeShellApplication {
      name = "claude-usage-report";
      runtimeInputs = [pkgs.claude-usage] ++ lib.optional (!isHomelab) pkgs.openssh;
      text = ''
        homelab() {
          ${
          if isHomelab
          then ''/run/wrappers/bin/sudo -u metrics /run/current-system/sw/bin/facts-load "$@"''
          else ''
            # The alias also forwards a port for the editor, which would fail while a terminal has it.
            ssh -o BatchMode=yes -o ConnectTimeout=20 -o ClearAllForwardings=yes -o ControlPath=none homelab \
              sudo -u metrics /run/current-system/sw/bin/facts-load "$@"
          ''
        }
        }
        since=$(homelab claude-since ${lib.escapeShellArg host})
        # First read, then send: reading all history takes two minutes, and the load may wait no longer.
        totals=$(claude-usage --host ${lib.escapeShellArg host} --own nickolaj-jepsen --work Digital-Udvikling --since "$since")
        homelab claude <<<"$totals"
      '';
    };
  in {
    config = lib.mkIf cfg.enable (lib.mkMerge [
      {
        assertions = [
          {
            assertion = config.fireproof.trusted;
            message = "fireproof.claude-code.usage-report needs the homelab ssh host, which only trusted hosts have.";
          }
        ];
      }
      (lib.mkIf pkgs.stdenv.hostPlatform.isLinux {
        systemd.user.services.claude-usage-report = {
          Unit.Description = "Send Claude Code token totals to the homelab";
          Service = {
            Type = "oneshot";
            ExecStart = lib.getExe report;
            Nice = 19;
            IOSchedulingClass = "idle";
            # The first run reads every transcript there is.
            TimeoutStartSec = "30min";
          };
        };
        systemd.user.timers.claude-usage-report = {
          Unit.Description = "Send Claude Code token totals to the homelab every hour";
          # Just after facts-phoenix, so both halves of a session's numbers are about as old.
          Timer = {
            OnCalendar = "*:10";
            Persistent = true;
          };
          Install.WantedBy = ["timers.target"];
        };
      })
      (lib.mkIf pkgs.stdenv.hostPlatform.isDarwin {
        launchd.agents.claude-usage-report = {
          enable = true;
          config = {
            ProgramArguments = [(lib.getExe report)];
            StartCalendarInterval = [{Minute = 10;}];
            LowPriorityIO = true;
            Nice = 19;
          };
        };
      })
    ]);
  };
}
