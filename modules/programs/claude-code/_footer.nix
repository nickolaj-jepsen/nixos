# What the `footer` mod draws in Claude Code that belongs to this machine rather than to the public
# plugin: the badge a session's account leads with, and the fill at which a plan's five-hour and
# weekly windows are worth a warning. The mod reads one document, named by `$CLAUDE_FOOTER_CONFIG` in
# the environment the session runs in (`apps/footer/src/claude.tsx` in agents), once a session: so
# each profile's launcher names its own file (default.nix), and a session nothing names a file for
# draws neither word — nothing is invented for the gap.
#
# Fast mode is absent on purpose. Claude's native input reports it and a mod is told nothing about
# it, so the mod never draws it whatever a document asks for; the native status line that could is
# retired (default.nix), and a second row is not worth one word.
#
# These are store paths a launcher names itself: nothing is installed under `~/.config`, so there is
# no copy to edit and no second source. The reader validates at its own boundary and says what it
# refused in the debug log, so a document this file gets wrong costs a word, never the row.
{pkgs}: let
  jsonFormat = pkgs.formats.json {};
  # The old line's threshold: a window below this much used is drawn as nothing.
  limits.warn = 70;
  # The personal account has no badge: one account needs no word saying which.
  personal = jsonFormat.generate "footer-plan-personal.json" {inherit limits;};
  work = jsonFormat.generate "footer-plan-work.json" {
    profile = "work";
    inherit limits;
  };
in {
  inherit personal work;
}
