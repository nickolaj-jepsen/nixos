{fpLib, ...}: {
  flake.modules.homeManager.dms-bar = {
    config,
    lib,
    pkgs,
    ...
  }: let
    inherit (config.fireproof) monitors;

    # Sub-keys of disabled features (border*, widgetOutline*, gothCorner*, autoHideDelay, popupGapsManual) are left out.
    commonBarSettings = {
      enabled = true;
      position = 0;

      spacing = 0;
      innerPadding = -4;
      bottomGap = -9;
      transparency = 0;
      widgetTransparency = 1;
      squareCorners = true;
      noBackground = false;
      gothCornersEnabled = false;
      borderEnabled = false;
      widgetOutlineEnabled = false;
      fontScale = 1;
      autoHide = false;
      openOnOverview = false;
      visible = true;
      popupGapsAuto = true;
      maximizeDetection = true;
      # Keep the bars' own transparency instead of taking popupTransparency.
      followInterfaceStyle = false;
    };

    # A per-metric system monitor; DMS fills each metric's graph/on defaults.
    sysmon = device: extra:
      {
        id = "sysmon";
        enabled = true;
        popout = "processes";
        label = "icon";
        metrics = [({inherit device;} // extra.metric)];
      }
      // removeAttrs extra ["metric"];

    primaryMonitor = fpLib.primaryMonitor monitors;
    primaryX = primaryMonitor.position.x or 0;
    secondaryMonitors = fpLib.secondaryMonitors monitors;

    primaryBar =
      commonBarSettings
      // {
        id = "default";
        name = "Primary Bar";

        # Primary sits flush against the screen edge, so it gets a roomier, rounded treatment.
        attachToScreenEdge = true;
        squareCorners = false;
        innerPadding = 0;
        widgetPadding = 12;
        barInsetPadding = 4;
        fontScale = 1.05;
        # Ignored while attachToScreenEdge is set (DMS forces 0); kept for when it isn't.
        spacing = 2;

        screenPreferences = [{name = primaryMonitor.name or "";}];
        showOnLastDisplay = true;
        leftWidgets = [
          {
            id = "launcherButton";
            enabled = true;
            launcherLogoMode = "os";
            launcherLogoContrast = 1;
          }
          "clock"
          "workspaceSwitcher"
          "dankActions:variant_ndw"
          {
            id = "runningApps";
            enabled = true;
            runningAppsGroupByApp = true;
            runningAppsCurrentWorkspace = true;
            runningAppsCurrentMonitor = true;
          }
        ];
        centerWidgets = [
          {
            id = "focusedWindow";
            enabled = true;
            focusedWindowShowAppName = false;
          }
        ];
        rightWidgets =
          [
            {
              id = "music";
              enabled = true;
              mediaSmoothLyrics = true;
            }
            "systemTray"
          ]
          ++ lib.optional config.fireproof.dev.ai-usage.enable "aiUsage"
          ++ [
            (sysmon "cpu" {
              metric.vals = ["usage"];
              style = "graph";
            })
            # RAM% · swap%: a zram near 100% is when the desktop starts to thrash.
            (sysmon "memory" {
              metric.vals = ["used" "swap"];
              style = "ring";
            })
            (sysmon "disk" {
              metric = {
                vals = ["space"];
                mount = "/";
                diskMode = 2; # free space, not percent used
              };
              style = "meter";
            })
            "controlCenterButton"
          ]
          ++ lib.optional config.fireproof.hardware.battery "battery"
          ++ ["notificationButton"];
      };

    # One bar per side of the primary, with the workspace switcher on the edge facing it.
    secondaryBar = side: onSide: let
      screens = builtins.filter (m: onSide m.position.x) secondaryMonitors;
    in
      lib.optional (screens != []) (commonBarSettings
        // {
          id = "secondary-${lib.toLower side}";
          name = "Secondary Bar (${side})";
          screenPreferences = map (m: {inherit (m) name;}) screens;
          showOnLastDisplay = false;
          leftWidgets = lib.optional (side == "Right") "workspaceSwitcher";
          centerWidgets = [];
          rightWidgets = lib.optional (side == "Left") "workspaceSwitcher";
        });
  in {
    config = lib.mkIf (config.fireproof.desktop.enable && pkgs.stdenv.isLinux) {
      programs.dank-material-shell.settings = {
        launcherStyle = "spotlight";

        # Bar draws its own background; the global drop shadow just muddies the edge.
        barElevationEnabled = false;

        centeringMode = "geometric";

        barConfigs = [primaryBar] ++ secondaryBar "Left" (x: x <= primaryX) ++ secondaryBar "Right" (x: x > primaryX);
      };
    };
  };
}
