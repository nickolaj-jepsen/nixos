{
  flake.modules.homeManager.dms-control-center = {
    config,
    lib,
    pkgs,
    ...
  }: let
    inherit (config.fireproof) hardware;
    columns = 8;
    tile = id: w: {
      inherit id w;
      enabled = true;
      h = 1;
    };
    small = id: tile id 1 // {small = true;};
    full = id: tile id columns;
    half = id: tile id (columns / 2);

    header = [
      (tile "user" (columns - 3))
      (small "settings")
      (small "lock")
      (small "power")
    ];
    body =
      [
        (
          if hardware.dimmableBacklight
          then half "volumeSlider"
          else full "volumeSlider"
        )
      ]
      ++ lib.optional hardware.dimmableBacklight (half "brightnessSlider")
      ++ [
        (half "audioOutput")
        (half "audioInput")
      ]
      ++ lib.optionals hardware.wifi [
        (half "wifi")
        (half "builtin_vpn")
      ]
      ++ [(full "bluetooth")]
      ++ lib.optional hardware.battery (full "battery")
      # nightMode drives DMS's own wlr-gamma engine (not a no-op); do not add wlsunset/gammastep.
      ++ [
        (half "darkMode")
        (half "nightMode")
      ];
    # The body's rows are all full, so it spans its cells over the width; edit takes the row after it.
    footerRow = 2 + lib.foldl' (n: t: n + t.w) 0 body / columns;
  in {
    config = lib.mkIf (config.fireproof.desktop.enable && pkgs.stdenv.isLinux) {
      programs.dank-material-shell.settings = {
        controlCenterColumns = columns;
        controlCenterWidgets =
          header
          ++ body
          ++ [
            (small "edit")
            (tile "runningApps" 4
              // {
                small = true;
                col = 0;
                row = footerRow;
              })
          ];
      };
    };
  };
}
