# What claude-footer draws that belongs to this machine rather than to the public command: the
# profile badge, whether fast mode is named, and the fill a plan's five-hour and weekly windows
# warn at. The command draws none of them for anyone who names no file, so each profile here gets
# one — and `statusline` is the command a session actually runs: it names the file for the profile
# the session is on, then execs the public command. The files are store paths that command names
# itself: nothing is installed under `~/.config`, so there is no copy to edit and no second source.
#
# Speed is deliberately absent: the line this replaced computed tokens/second from the
# transcript's last reply, which is not the live generation speed pi's footer reports.
{
  pkgs,
  # The public command, exactly as the agents input packaged it.
  command,
}: let
  jsonFormat = pkgs.formats.json {};
  shared = {
    # `.fast_mode` is the host's own word; this only says whether to draw it.
    fast = true;
    # The old line's threshold: a window below this much used is drawn as nothing.
    limits.warn = 70;
  };
  # Validated against the pinned command's own parser: an unknown key is only ignored at runtime.
  generate = name: settings: let
    file = jsonFormat.generate "claude-footer-${name}.json" settings;
  in
    pkgs.runCommand "claude-footer-${name}.json" {} ''
      CLAUDE_FOOTER_CONFIG=${file} ${command} --check-config >/dev/null
      cp ${file} $out
    '';
  personal = generate "personal" shared;
  work = generate "work" (shared // {profile = "work";});
in {
  inherit personal work;
  # The configured `statusLine` command. A session may name its own file (an explicit
  # `CLAUDE_FOOTER_CONFIG` wins); otherwise the config dir decides, with the suffix the line this
  # replaced matched itself, so a session started straight from the binary (`CLAUDE_CONFIG_DIR=…`,
  # no launcher) draws the same words as one started by its wrapper. Export and exec only: a
  # shell's own output would become part of the row.
  statusline = pkgs.writeShellApplication {
    name = "claude-footer-statusline";
    text = ''
      if [ -z "''${CLAUDE_FOOTER_CONFIG:-}" ]; then
        case "''${CLAUDE_CONFIG_DIR:-}" in
          *.claude-work) export CLAUDE_FOOTER_CONFIG=${work} ;;
          *) export CLAUDE_FOOTER_CONFIG=${personal} ;;
        esac
      fi
      exec ${command} "$@"
    '';
  };
}
