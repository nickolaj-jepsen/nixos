# Backport nixpkgs' orjson -> meteorjson shim into each app's own Python
# package set. Immich ML uses unstable, SABnzbd uses stable.
{
  inputs,
  pkgs,
}: let
  patched = pkgs.python3Packages.overrideScope (final: _:
    pkgs.lib.genAttrs ["meteorjson" "meteorjson-orjson" "orjson"] (
      name: final.callPackage (inputs.nixpkgs-orjson + "/pkgs/development/python-modules/${name}") {}
    ));
  # Only swap direct dependencies. Overriding Python globally rebuilds PyTorch
  # and ONNX through unrelated test dependencies.
in
  map (dep:
    if dep.pname or null == "orjson"
    then patched.orjson
    else dep)
