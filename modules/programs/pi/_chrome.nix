# `apps/chrome`'s own contract (`apps/chrome/README.md`): what a machine says about the
# frame. The palette itself is pi's theme (settings.theme, from ./_theme.nix); the roles
# only say which of the theme's colours the secondary words borrow, so they are left at
# the app's neutral defaults — `dim`, and the effort chip in pi's own thinking colour,
# which is what the frame this replaced painted. What is personal here is the spending
# policy and the router whose real provider is worth naming.
{
  # A model on the Anthropic credit spends the reserve, so it stays the alarm colour.
  watched = ["anthropic"];
  # `auto` picks a provider; name the one that answered.
  routed = ["auto/deepseek-v4.1-flash"];
}
