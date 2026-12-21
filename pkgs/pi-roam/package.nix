# Pi Roam's server (https://pi.dev/roam), packaged by nickolaj-jepsen/agents at the build
# ./manifest.json names: the stable channel's, which the nightly update keeps current.
{
  inputs,
  lib,
  pkgs,
}:
inputs.agents.lib.piRoamFor {
  inherit pkgs;
  manifest = lib.importJSON ./manifest.json;
}
