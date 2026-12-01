{
  shared.fireproof.monitors = [
    # Left: Gigabyte M27Q.
    {
      name = "DP-1";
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
    # Right: Acer XB271HU.
    {
      name = "DP-2";
      resolution = {
        width = 2560;
        height = 1440;
      };
      refreshRateNiri = 165.000;
      vrr = true;
      position = {
        x = 5120;
        y = 0;
      };
    }
  ];
}
