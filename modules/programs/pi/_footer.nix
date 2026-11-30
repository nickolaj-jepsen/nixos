# `apps/footer`'s own contract (`apps/footer/README.md`): what a machine says about the line
# under the editor. The palette itself is pi's theme (settings.theme, from ./_theme.nix); the
# roles only say which of the theme's colours the secondary words borrow, so they are left at
# the app's neutral defaults — `dim`, and the effort chip in pi's own thinking colour, which is
# what the line this replaced painted. What is personal here is the spending policy and the
# router whose real provider is worth naming.
#
# Read as `$PI_FOOTER_CONFIG`. The line was chrome's until the two split, and chrome reads no
# configuration file at all now: it keeps the frame around pi's prompt. The words did not change
# with the file name, and the footer still reads `$PI_CHROME_CONFIG` when `$PI_FOOTER_CONFIG` is
# unset, so a machine that named the old variable keeps the row it had.
{
  # A model on the Anthropic credit spends the reserve, so it stays the alarm colour.
  watched = ["anthropic"];
  # `auto` picks a provider; name the one that answered.
  routed = ["auto/deepseek-v4.1-flash"];
}
