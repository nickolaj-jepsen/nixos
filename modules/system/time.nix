{
  flake.modules.nixos.time = _: {
    time.timeZone = "Europe/Copenhagen";
  };
  flake.modules.darwin.time = _: {
    time.timeZone = "Europe/Copenhagen";
  };
}
