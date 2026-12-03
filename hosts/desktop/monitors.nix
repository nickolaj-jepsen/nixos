{
  # identity places each monitor whichever port it is in. The connectors only feed the kernel's
  # boot modes; after moving cables, `umbriel outputs` shows the new ones.
  shared.fireproof.monitors = [
    # Left: Gigabyte M27Q.
    {
      identity = "GIGA-BYTE TECHNOLOGY CO., LTD. M27Q 23250B002073";
      name = "DP-3";
      resolution = {
        width = 2560;
        height = 1440;
      };
      refreshRate = 170.001;
      position = {
        x = 0;
        y = 0;
      };
    }
    # Center: Gigabyte GO27Q24A.
    {
      identity = "GIGA-BYTE TECHNOLOGY CO., LTD. GO27Q24A 0x01010101";
      name = "DP-2";
      primary = true;
      resolution = {
        width = 2560;
        height = 1440;
      };
      refreshRate = 239.970;
      position = {
        x = 2560;
        y = 0;
      };
    }
    # Right: Acer XB271HU.
    {
      identity = "Acer Technologies XB271HU A #ASMc3OUUl2fd";
      name = "DP-1";
      resolution = {
        width = 2560;
        height = 1440;
      };
      refreshRate = 165.000;
      position = {
        x = 5120;
        y = 0;
      };
    }
  ];
}
