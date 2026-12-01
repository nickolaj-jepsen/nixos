{
  shared.fireproof.monitors = [
    # Left: Gigabyte M27Q.
    {
      name = "DP-2";
      resolution = {
        width = 2560;
        height = 1440;
      };
      refreshRateNiri = 170.001;
      vrr = true;
      position = {
        x = 0;
        y = 0;
      };
    }
    # Center: Gigabyte GO27Q24A.
    {
      name = "DP-3";
      primary = true;
      resolution = {
        width = 2560;
        height = 1440;
      };
      refreshRateNiri = 239.970;
      vrr = true;
      position = {
        x = 2560;
        y = 0;
      };
    }
    # Right: Acer XB271HU. Its HDMI input tops out at 60 Hz for 1440p.
    {
      name = "HDMI-A-1";
      resolution = {
        width = 2560;
        height = 1440;
      };
      refreshRateNiri = 59.951;
      position = {
        x = 5120;
        y = 0;
      };
    }
    # Odyssey G5: cabled but unused.
    {
      name = "DP-1";
      enable = false;
    }
  ];
}
