# The agents `footer` plugin's config (plugins/footer/README.md), read as $PI_FOOTER_CONFIG.
# The palette is pi's theme (./_theme.nix); what is personal here is the spending policy and
# the router whose real provider is worth naming.
{
  # A model on the Anthropic credit spends the reserve, so it stays the alarm colour.
  watched = ["anthropic"];
  # `auto` picks a provider; name the one that answered.
  routed = ["auto/deepseek-v4.1-flash"];
}
